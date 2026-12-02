/**
 * The bundled desktop viewer: one muted video on a black stage, fed by the forked Mac client, which reaches
 * the Mac only through the native bridge (transport, check and redial are all native's).
 */
import { createDesktopClient } from './upstream/desktopClient'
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

let pc: RTCPeerConnection | null = null
let n = 0
const client = createDesktopClient({
  transport: () => bridgeTransport(post, ++n, inbox),
  check: () => askCheck(post),
  beforeRedial: () => askBeforeRedial(post),
  guest: false,
  // Kept so the debug probe can read this connection's stats.
  createPeerConnection: () => (pc = new RTCPeerConnection({ iceServers: [] })),
})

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
client.on('track', (stream) => {
  if (video.srcObject !== stream) video.srcObject = stream
  play(() => fire({ t: 'event', e: 'needsPlay', d: {} }))
})
inbox.onPlay(() => play(() => {}))
client.on('status', (s) => {
  if (s.kind !== 'streaming') setPicture(false)
  fire({ t: 'event', e: 'status', d: { s: s.kind } })
})

let probeTimer: ReturnType<typeof setInterval> | null = null
inbox.onInit((debug) => {
  if (!debug || probeTimer !== null) return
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
client.start()
