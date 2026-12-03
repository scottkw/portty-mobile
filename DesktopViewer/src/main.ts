/**
 * The bundled desktop viewer: one muted video on a black stage, fed by the forked Mac client, which reaches
 * the Mac only through the native bridge. The client keeps the Mac viewer's reconnect machine; native only answers
 * check and beforeRedial, and sends wake, suspend and resume.
 */
import { createDesktopClient, type DesktopClient } from './upstream/desktopClient'
import { askBeforeRedial, askCheck, bridgeTransport, createInbox, nativePost, type PageMessage } from './bridge/bridge'

const post = nativePost(window)
const fire = (m: PageMessage) => void post(m).catch(() => {})
const inbox = createInbox()
window.porttyBridge = { receive: inbox.receive }

const video = document.createElement('video')
// Safari's autoplay policy reads the attributes, not only the properties.
for (const a of ['muted', 'autoplay', 'playsinline']) video.setAttribute(a, '')
video.muted = true
document.body.appendChild(video)

let picture = false
const setPicture = (on: boolean) => {
  if (on === picture) return
  picture = on
  fire({ t: 'event', e: 'picture', d: { on } })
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

let pc: RTCPeerConnection | null = null
// The transport generation runs across clients, so a stopped client's late messages never match the current one.
let n = 0
let client: DesktopClient | null = null

/** A new client: stop() is final, so every resume builds one (RESEARCH Pattern 6). The client owns redial and wake. */
function startClient() {
  const c = createDesktopClient({
    transport: () => bridgeTransport(post, ++n, inbox),
    check: () => askCheck(post),
    beforeRedial: () => askBeforeRedial(post),
    guest: false,
    // Kept so the debug probe can read this connection's stats.
    createPeerConnection: () => (pc = new RTCPeerConnection({ iceServers: [] })),
  })
  client = c
  c.on('track', (stream) => {
    if (c !== client) return
    if (video.srcObject !== stream) video.srcObject = stream
    play(() => fire({ t: 'event', e: 'needsPlay', d: {} }))
  })
  c.on('status', (s) => {
    if (c !== client) return
    if (s.kind !== 'streaming') setPicture(false)
    fire({ t: 'event', e: 'status', d: { s: s.kind } })
  })
  c.start()
}

inbox.onCommand('play', () => play(() => {}))
// Native's foreground and network signals; the page keeps its own visibilitychange, pageshow and online sources.
inbox.onCommand('wake', () => client?.wake('external'))
// Background: stop the client, which closes the peer connection, so the Mac's encoder stops.
inbox.onCommand('suspend', () => {
  client?.stop()
  client = null
  setPicture(false)
})
inbox.onCommand('resume', () => {
  if (!client) startClient()
})

let probeTimer: ReturnType<typeof setInterval> | null = null
inbox.onCommand('init', (m) => {
  if (m.debug !== true || probeTimer !== null) return
  const h264 = typeof RTCRtpReceiver !== 'undefined' && !!RTCRtpReceiver.getCapabilities?.('video')?.codecs.some((c) => c.mimeType.toLowerCase() === 'video/h264')
  probeTimer = setInterval(async () => {
    let frames = 0
    try {
      ;(await pc?.getStats())?.forEach((s) => {
        if (s.type === 'inbound-rtp' && s.kind === 'video') frames = s.framesDecoded ?? 0
      })
    } catch {
      // closed connection: report zero frames
    }
    fire({ t: 'event', e: 'probe', d: { secure: window.isSecureContext, rtc: typeof RTCPeerConnection === 'function', h264, frames } })
  }, 1000)
})

fire({ t: 'ready' })
startClient()
