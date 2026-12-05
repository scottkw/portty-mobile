import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it, vi } from 'vitest'
import { bridgeTransport, createInbox, type PageMessage } from '../bridge'

const fixtures: Record<string, { wire: object }> = Object.fromEntries(
  readFileSync(
    resolve(import.meta.dirname, '../../../../PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1/signal-v1.jsonl'),
    'utf8',
  )
    .split('\n')
    .filter((l) => l.trim() !== '')
    .map((l) => {
      const f = JSON.parse(l) as { name: string; wire: object }
      return [f.name, f]
    }),
)

const signal = (k: string, n: number, extra: object = {}) => JSON.stringify({ v: 1, t: 'signal', k, n, ...extra })

function setup(n = 1) {
  const posted: PageMessage[] = []
  const post = vi.fn(async (m: PageMessage) => {
    posted.push(m)
  })
  const inbox = createInbox()
  const t = bridgeTransport(post, n, inbox)
  const got: unknown[] = []
  const closed: number[] = []
  let opened = 0
  t.onOpen(() => opened++)
  t.onMessage((m) => got.push(m))
  t.onClose((c) => closed.push(c))
  return { posted, inbox, t, got, closed, opened: () => opened }
}

describe('bridgeTransport', () => {
  it('open posts signal.open with its generation', () => {
    expect(setup(3).posted).toEqual([{ t: 'signal.open', n: 3 }])
  })

  it('delivers opened, frames (parsed) and close for its generation', () => {
    const s = setup(2)
    s.inbox.receive(signal('opened', 2))
    s.inbox.receive(signal('frame', 2, { text: JSON.stringify(fixtures['hello-server'].wire) }))
    s.inbox.receive(signal('close', 2, { code: 4410 }))
    expect(s.opened()).toBe(1)
    expect(s.got).toEqual([fixtures['hello-server'].wire])
    expect(s.closed).toEqual([4410])
  })

  it('drops a non-JSON frame', () => {
    const s = setup()
    s.inbox.receive(signal('frame', 1, { text: 'not json' }))
    s.inbox.receive('not json either')
    expect(s.got).toEqual([])
  })

  it('drops a frame from another generation (edge: DESK-01 ordering)', () => {
    const s = setup(2)
    s.inbox.receive(signal('frame', 1, { text: '{"type":"answer","sdp":"old"}' }))
    s.inbox.receive(signal('opened', 1))
    s.inbox.receive(signal('close', 1, { code: 1000 }))
    expect(s.got).toEqual([])
    expect(s.opened()).toBe(0)
    expect(s.closed).toEqual([])
  })

  it('send posts signal.send with the JSON text untouched; close posts the code', () => {
    const s = setup(4)
    const hello = fixtures['hello-viewer'].wire
    s.t.send(hello)
    s.t.close(4000)
    s.t.close()
    expect(s.posted.slice(1)).toEqual([
      { t: 'signal.send', n: 4, frame: JSON.stringify(hello) },
      { t: 'signal.close', n: 4, code: 4000 },
      { t: 'signal.close', n: 4, code: 1000 },
    ])
  })
})

// An EventTarget: the page watches each peer connection for a blocked media path.
class FakePC extends EventTarget {
  ontrack: unknown = null
  onconnectionstatechange: unknown = null
  onicegatheringstatechange: unknown = null
  iceGatheringState = 'complete'
  connectionState = 'new'
  localDescription: { type: string; sdp: string } | null = null
  createDataChannel() {
    return { readyState: 'connecting' }
  }
  addTransceiver() {}
  async createOffer() {
    return { type: 'offer', sdp: 'v=0\r\nfake-offer\r\n' }
  }
  async setLocalDescription(d: { type: string; sdp: string }) {
    this.localDescription = d
  }
  async setRemoteDescription() {}
  getReceivers() {
    return []
  }
  close() {}
}

describe('page (main.ts) with a fake native', () => {
  it('posts ready, relays the opening exchange untouched, and never posts a URL or a cap', async () => {
    const raw: string[] = []
    vi.stubGlobal('RTCPeerConnection', FakePC)
    window.webkit = { messageHandlers: { portty: { postMessage: async (s: string) => void raw.push(s) } } }
    await import('../../main')
    // Native answers ready with init, which starts the first client.
    window.porttyBridge!.receive(JSON.stringify({ v: 1, t: 'cmd', c: 'init', debug: false, mode: 'own' }))
    const msgs = () => raw.map((s) => JSON.parse(s) as Record<string, unknown>)

    // Events (the starting sound off) may sit between; the protocol messages keep this order.
    const protocol = msgs().filter((m) => m.t !== 'event')
    expect(protocol[0]).toEqual({ v: 1, t: 'ready' })
    expect(protocol[1]).toEqual({ v: 1, t: 'signal.open', n: 1 })

    const receive = window.porttyBridge!.receive
    receive(signal('opened', 1))
    await vi.waitFor(() => expect(msgs().some((m) => m.t === 'signal.send')).toBe(true))
    const sends = () => msgs().filter((m) => m.t === 'signal.send')
    expect(JSON.parse(sends()[0].frame as string)).toEqual(fixtures['hello-viewer-audio'].wire)

    receive(signal('frame', 1, { text: JSON.stringify(fixtures['hello-server'].wire) }))
    await vi.waitFor(() => expect(sends().length).toBe(2))
    // The client's own JSON.stringify of its offer, relayed untouched.
    expect(sends()[1]).toEqual({
      v: 1,
      t: 'signal.send',
      n: 1,
      frame: JSON.stringify({ type: 'offer', sdp: 'v=0\r\nfake-offer\r\n' }),
    })

    for (const s of raw) {
      expect(s).not.toMatch(/"cap"\s*:/)
      expect(s).not.toMatch(/[a-z]+:\/\//i)
    }
  })

  // iOS (Low Power Mode) refuses play() without a user gesture: the video then never gets loadeddata, so no picture.
  it('asks native once when play() is refused, and plays inside the native play command', async () => {
    vi.resetModules()
    const raw: string[] = []
    const made: FakePC[] = []
    vi.stubGlobal(
      'RTCPeerConnection',
      class extends FakePC {
        constructor() {
          super()
          made.push(this)
        }
      },
    )
    const refused = () => Promise.reject(new DOMException('refused', 'NotAllowedError'))
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockImplementation(refused)
    window.webkit = { messageHandlers: { portty: { postMessage: async (s: string) => void raw.push(s) } } }
    await import('../../main')
    // Native answers ready with init, which starts the first client.
    window.porttyBridge!.receive(JSON.stringify({ v: 1, t: 'cmd', c: 'init', debug: false, mode: 'own' }))
    const msgs = () => raw.map((s) => JSON.parse(s) as Record<string, unknown>)
    const asks = () => msgs().filter((m) => m.t === 'event' && m.e === 'needsPlay')

    const receive = window.porttyBridge!.receive
    receive(signal('opened', 1))
    receive(signal('frame', 1, { text: JSON.stringify(fixtures['hello-server'].wire) }))
    await vi.waitFor(() => expect(msgs().filter((m) => m.t === 'signal.send').length).toBe(2))
    const ontrack = made[0].ontrack as (e: unknown) => void
    ontrack({ track: { kind: 'video' }, streams: [{}] })
    await vi.waitFor(() => expect(asks()).toEqual([{ v: 1, t: 'event', e: 'needsPlay', d: {} }]))
    expect(play).toHaveBeenCalledTimes(1)

    receive(JSON.stringify({ v: 1, t: 'cmd', c: 'play' }))
    // Synchronously inside native's call: that call is the gesture.
    expect(play).toHaveBeenCalledTimes(2)
    // A refused retry does not ask again (no ping-pong with native).
    await new Promise((r) => setTimeout(r, 0))
    expect(asks().length).toBe(1)
    play.mockRestore()
  })
})
