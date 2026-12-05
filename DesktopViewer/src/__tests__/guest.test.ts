import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type * as Upstream from '../upstream/desktopClient'

// Every client option set main.ts passes, so the guest flag can be checked; the client itself is the real one.
const opts = vi.hoisted(() => [] as Upstream.DesktopClientOptions[])
vi.mock('../upstream/desktopClient', async (importOriginal) => {
  const real = await importOriginal<typeof Upstream>()
  return {
    ...real,
    createDesktopClient: (o: Upstream.DesktopClientOptions) => {
      opts.push(o)
      return real.createDesktopClient(o)
    },
  }
})

const pcs = vi.hoisted(() => [] as unknown[])
class FakePC extends EventTarget {
  constructor() {
    super()
    pcs.push(this)
  }
  signalingState = 'have-local-offer'
  iceConnectionState = 'new'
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

const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })
const signal = (k: string, n: number, extra: object = {}) => JSON.stringify({ v: 1, t: 'signal', k, n, ...extra })

// The share server's lines as v2.0.1 sends them (vendored fixture).
const fixture = readFileSync(
  resolve(import.meta.dirname, '../../../PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1/signal-guest-v1.jsonl'),
  'utf8',
)
  .split('\n')
  .filter((l) => l.trim() !== '')
  .map((l) => JSON.parse(l) as { name: string; wire: Record<string, unknown> })
const wire = (name: string) => fixture.find((f) => f.name === name)!.wire
const frame = (name: string) => signal('frame', 1, { text: JSON.stringify(wire(name)) })

let raw: string[]
const events = (e: string) =>
  raw.map((s) => JSON.parse(s) as { t: string; e?: string; d?: unknown }).filter((m) => m.t === 'event' && m.e === e)
const sentTypes = () =>
  raw
    .map((s) => JSON.parse(s) as { t: string; frame?: string })
    .filter((m) => m.t === 'signal.send')
    .map((m) => (JSON.parse(m.frame!) as { type: string }).type)

/** A page after native's init, with a fake native that answers check with retry and beforeRedial with stop. */
async function loadPage(mode: 'own' | 'guest') {
  vi.resetModules()
  opts.length = 0
  pcs.length = 0
  raw = []
  vi.stubGlobal('RTCPeerConnection', FakePC)
  window.webkit = {
    messageHandlers: {
      portty: {
        postMessage: async (s: string) => {
          raw.push(s)
          const t = (JSON.parse(s) as { t: string }).t
          return t === 'check' ? 'retry' : t === 'beforeRedial' ? 'stop' : undefined
        },
      },
    },
  }
  await import('../main')
  const receive = window.porttyBridge!.receive
  receive(cmd('init', { debug: false, mode }))
  receive(signal('opened', 1))
  await vi.waitFor(() => expect(sentTypes()).toEqual(['hello']))
  return receive
}

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('guest page', () => {
  it('makes a guest client and sends no offer until admitted', async () => {
    const receive = await loadPage('guest')
    expect(opts.map((o) => o.guest)).toEqual([true])
    receive(frame('hello-guest'))
    receive(frame('admission-waiting'))
    await vi.waitFor(() => expect(events('admission').length).toBe(1))
    expect(pcs.length).toBe(0)
    expect(sentTypes()).toEqual(['hello'])

    receive(frame('admission-admitted'))
    await vi.waitFor(() => expect(sentTypes()).toContain('offer'))
    expect(events('admission').map((m) => m.d)).toEqual([{ state: 'waiting' }, { state: 'admitted' }])
  })

  it("forwards the hello's rights once, then every later rights message", async () => {
    const receive = await loadPage('guest')
    receive(frame('hello-guest'))
    await vi.waitFor(() => expect(events('rights').length).toBe(1))
    const rights = () => events('rights').map((m) => m.d as { control: boolean; clipboard: boolean; surface: boolean })
    expect(rights()[0]).toMatchObject({ control: false, clipboard: false, surface: false })

    receive(frame('admission-admitted'))
    receive(frame('rights-control-and-clipboard'))
    await vi.waitFor(() => expect(events('rights').length).toBe(2))
    expect(rights()[1]).toMatchObject({ control: true, clipboard: true, surface: false })
    receive(frame('rights-view-only'))
    await vi.waitFor(() => expect(events('rights').length).toBe(3))
    expect(rights()[2]).toMatchObject({ control: false, clipboard: false, surface: false })
  })

  it('forwards the lease with its cleaned name only for another guest, beside control', async () => {
    const receive = await loadPage('guest')
    receive(frame('hello-guest'))
    receive(frame('admission-admitted'))
    receive(frame('lease-other'))
    receive(frame('lease-owner'))
    await vi.waitFor(() => expect(events('lease').length).toBe(2))
    expect(events('lease').map((m) => m.d)).toEqual([
      { state: 'other', name: 'Ada' },
      { state: 'owner', name: '' },
    ])
    expect(events('control').map((m) => m.d)).toEqual([{ heldAtMac: false }, { heldAtMac: true }])
  })

  it('posts guest_final with its reason on a denied close, and never redials', async () => {
    const receive = await loadPage('guest')
    receive(frame('hello-guest'))
    receive(frame('admission-waiting'))
    const denied = wire('close-denied') as { close: number }
    receive(signal('close', 1, { code: denied.close }))
    await vi.waitFor(() => expect(events('status').some((m) => (m.d as { s: string }).s === 'guest_final')).toBe(true))
    expect(events('status').at(-1)!.d).toEqual({ s: 'guest_final', reason: 'denied' })
    expect(raw.filter((s) => s.includes('"t":"signal.open"')).length).toBe(1)
    expect(raw.some((s) => s.includes('"t":"beforeRedial"'))).toBe(false)
  })

  it('posts nothing that names a capability or a URL', async () => {
    const receive = await loadPage('guest')
    for (const name of [
      'hello-guest',
      'admission-waiting',
      'admission-admitted',
      'rights-control-and-clipboard',
      'lease-other',
    ])
      receive(frame(name))
    receive(signal('close', 1, { code: 4432 }))
    await vi.waitFor(() => expect(events('status').length).toBeGreaterThan(0))
    for (const s of raw) expect(s).not.toMatch(/cap=|"cap"|https?:|wss?:/)
  })
})

describe('own-account page', () => {
  it('keeps the lease to control and posts no lease event', async () => {
    const receive = await loadPage('own')
    expect(opts.map((o) => o.guest)).toEqual([false])
    receive(frame('hello-guest'))
    receive(frame('lease-physical'))
    await vi.waitFor(() => expect(events('control').length).toBe(1))
    expect(events('lease')).toEqual([])
  })
})
