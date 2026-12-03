import { afterEach, describe, expect, it, vi } from 'vitest'
import type * as Upstream from '../upstream/desktopClient'

type Wrapped = Upstream.DesktopClient & {
  start: ReturnType<typeof vi.fn>
  stop: ReturnType<typeof vi.fn>
  wake: ReturnType<typeof vi.fn>
  on: ReturnType<typeof vi.fn>
}

// Every client main.ts makes, still the real upstream client, with spies on the calls the page makes.
const made = vi.hoisted(() => [] as Wrapped[])
vi.mock('../upstream/desktopClient', async (importOriginal) => {
  const real = await importOriginal<typeof Upstream>()
  return {
    ...real,
    createDesktopClient: (opts: Upstream.DesktopClientOptions) => {
      const c = real.createDesktopClient(opts)
      const w = { ...c, start: vi.fn(c.start), stop: vi.fn(c.stop), wake: vi.fn(c.wake), on: vi.fn(c.on) } as Wrapped
      made.push(w)
      return w
    },
  }
})

class FakePC {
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

let raw: string[]
const msgs = () => raw.map((s) => JSON.parse(s) as Record<string, unknown>)
const ofType = (t: string) => msgs().filter((m) => m.t === t)

/** A fresh page with a fake native that answers check with retry and beforeRedial with go. */
async function loadPage() {
  vi.resetModules()
  made.length = 0
  raw = []
  vi.stubGlobal('RTCPeerConnection', FakePC)
  window.webkit = {
    messageHandlers: {
      portty: {
        postMessage: async (s: string) => {
          raw.push(s)
          const t = (JSON.parse(s) as { t: string }).t
          return t === 'check' ? 'retry' : t === 'beforeRedial' ? 'go' : undefined
        },
      },
    },
  }
  await import('../main')
  return window.porttyBridge!.receive
}

afterEach(() => {
  // No client from one test may redial into the next.
  window.porttyBridge?.receive(cmd('suspend'))
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('page lifecycle commands', () => {
  it('suspend stops the client; resume makes a second one and never restarts the stopped one', async () => {
    const receive = await loadPage()
    expect(made.length).toBe(1)
    expect(ofType('signal.open')).toEqual([{ v: 1, t: 'signal.open', n: 1 }])

    receive(cmd('suspend'))
    expect(made[0].stop).toHaveBeenCalledTimes(1)
    // Stopping closes the signalling (and the peer connection with it).
    expect(ofType('signal.close')).toEqual([{ v: 1, t: 'signal.close', n: 1, code: 1000 }])

    receive(cmd('resume'))
    expect(made.length).toBe(2)
    expect(made[1]).not.toBe(made[0])
    expect(made[0].start).toHaveBeenCalledTimes(1)
    expect(made[1].start).toHaveBeenCalledTimes(1)
    expect(ofType('signal.open').at(-1)).toEqual({ v: 1, t: 'signal.open', n: 2 })

    // A resume while a client runs makes nothing.
    receive(cmd('resume'))
    expect(made.length).toBe(2)
  })

  it("wake forwards 'external' to the running client", async () => {
    const receive = await loadPage()
    receive(cmd('wake', { reason: 'external' }))
    expect(made[0].wake).toHaveBeenCalledWith('external')
  })

  it('posts status changes in order, and nothing from a stopped client', async () => {
    const receive = await loadPage()
    const onStatus = made[0].on.mock.calls.find(([e]) => e === 'status')![1] as (s: Upstream.ClientStatus) => void
    for (const kind of ['reconnecting', 'unreachable', 'streaming', 'reconnecting'] as const) onStatus({ kind })
    const statuses = () => ofType('event').filter((m) => m.e === 'status').map((m) => (m.d as { s: string }).s)
    expect(statuses()).toEqual(['reconnecting', 'unreachable', 'streaming', 'reconnecting'])

    receive(cmd('suspend'))
    onStatus({ kind: 'streaming' })
    expect(statuses().length).toBe(4)
  })
})
