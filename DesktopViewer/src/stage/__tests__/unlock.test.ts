import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// The page with a scripted client in place of the forked one; its sendUnlock is the fake data channel. The password is
// an obviously fake value, and no assertion prints it or its bytes: each check is reduced to a boolean first.
const FAKE = 'fake-pw-ünï-🔑-0451'

interface Sent {
  /** The array the page handed to the channel, as it is after the call returned. */
  ref: Uint8Array
  /** The bytes as they were at send time. */
  bytes: number[]
}
interface FakeClient {
  handlers: Map<string, Set<(v: unknown) => void>>
  emit(e: string, v: unknown): void
  sent: Sent[]
  open: boolean
}
const made = vi.hoisted(() => [] as FakeClient[])
vi.mock('../../upstream/desktopClient', () => ({
  createDesktopClient: () => {
    const handlers = new Map<string, Set<(v: unknown) => void>>()
    const c: FakeClient = { handlers, emit: (e, v) => handlers.get(e)?.forEach((h) => h(v)), sent: [], open: true }
    made.push(c)
    return {
      start: () => {},
      stop: () => {},
      wake: () => {},
      on: (e: string, cb: (v: unknown) => void) => {
        if (!handlers.has(e)) handlers.set(e, new Set())
        handlers.get(e)!.add(cb)
        return () => handlers.get(e)?.delete(cb)
      },
      sendInput: () => true,
      sendUnlock: (b: Uint8Array) => {
        c.sent.push({ ref: b, bytes: Array.from(b) })
        return c.open
      },
      currentEpoch: () => 1,
    }
  },
}))

class FakePC extends EventTarget {
  iceConnectionState = 'new'
  close() {}
}

const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })
let raw: string[]
let client: FakeClient
let receive: (json: string) => void
const unlockEvents = () =>
  raw
    .map((s) => JSON.parse(s) as { t: string; e?: string; d?: object })
    .filter((m) => m.t === 'event' && m.e === 'unlock')

async function loadPage() {
  vi.resetModules()
  made.length = 0
  raw = []
  document.body.innerHTML = ''
  vi.stubGlobal('RTCPeerConnection', FakePC)
  window.webkit = {
    messageHandlers: {
      portty: {
        postMessage: async (s: string) => {
          raw.push(s)
        },
      },
    },
  }
  await import('../../main')
  // Native answers ready with init, which starts the first client.
  window.porttyBridge!.receive(JSON.stringify({ v: 1, t: 'cmd', c: 'init', debug: false, mode: 'own' }))
  receive = window.porttyBridge!.receive
  client = made[0]
  client.emit('rights', { control: true, clipboard: true, surface: true })
  client.emit('caps', { audio: false, unlock: true })
  client.emit('status', { kind: 'streaming' })
  client.emit('state', { state: 'locked', viewers: 1, locked: true })
}

beforeEach(() => {
  vi.useFakeTimers()
})

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('unlock: the password crosses the data channel once', () => {
  it('sends one binary message, 0x01 then the UTF-8 of the password', async () => {
    await loadPage()
    receive(cmd('unlock', { password: FAKE }))
    expect(client.sent.length).toBe(1)
    const want = [0x01, ...new TextEncoder().encode(FAKE)]
    const same = client.sent[0].bytes.length === want.length && client.sent[0].bytes.every((b, i) => b === want[i])
    expect(same).toBe(true)
  })

  it('zeroes the array once it has been sent', async () => {
    await loadPage()
    receive(cmd('unlock', { password: FAKE }))
    const { ref } = client.sent[0]
    expect(ref.length).toBeGreaterThan(1)
    expect(ref.every((b) => b === 0)).toBe(true)
  })

  it('also zeroes the array when the channel is not open, and says it could not send', async () => {
    await loadPage()
    client.open = false
    receive(cmd('unlock', { password: FAKE }))
    expect(client.sent[0].ref.every((b) => b === 0)).toBe(true)
    expect(unlockEvents()).toEqual([
      { v: 1, t: 'event', e: 'unlock', d: { state: 'error', failures: 0, waitMs: 0, reason: '', byPortty: false } },
    ])
  })

  it('an empty, missing or non-string password sends nothing', async () => {
    await loadPage()
    receive(cmd('unlock', { password: '' }))
    receive(cmd('unlock'))
    receive(cmd('unlock', { password: 451 }))
    expect(client.sent.length).toBe(0)
  })

  it('no message to native carries the password, before or after the Mac answers', async () => {
    await loadPage()
    receive(cmd('unlock', { password: FAKE }))
    client.emit('unlock', { state: 'unlocking', failures: 0, waitMs: 0, reason: '', byPortty: false })
    client.emit('unlock', { state: 'failed', failures: 1, waitMs: 0, reason: '', byPortty: false })
    client.open = false
    receive(cmd('unlock', { password: FAKE }))
    const leaked = raw.some((s) => s.includes(FAKE) || s.includes('fake-pw'))
    expect(raw.length).toBeGreaterThan(0)
    expect(leaked).toBe(false)
  })
})

describe('unlock: DEBUG dry input', () => {
  it('dryUnlockSendsNothing: sendUnlock is never called, the probe gets unlock, nothing typed reaches native', async () => {
    await loadPage()
    const encode = await import('../../upstream/unlockSecret')
    const zero = vi.spyOn(encode, 'zeroBytes')
    receive(cmd('init', { debug: true }))
    receive(cmd('testMode', { dryInput: true }))
    receive(cmd('unlock', { password: FAKE }))
    expect(client.sent.length).toBe(0)
    // The encoded bytes were still zeroed.
    expect(zero).toHaveBeenCalledTimes(1)
    expect(zero.mock.calls[0][0].every((b: number) => b === 0)).toBe(true)
    const probes = raw
      .map((s) => JSON.parse(s) as { e?: string; d?: { s?: string } })
      .filter((m) => m.e === 'inputProbe')
    expect(probes.map((m) => m.d?.s)).toEqual(['unlock'])
    expect(unlockEvents().map((m) => m.d)).toEqual([
      { state: 'error', failures: 0, waitMs: 0, reason: '', byPortty: false },
    ])
    expect(raw.some((s) => s.includes(FAKE) || s.includes('fake-pw'))).toBe(false)
  })

  it('testMode without a debug init leaves unlock sending', async () => {
    await loadPage()
    receive(cmd('testMode', { dryInput: true }))
    receive(cmd('unlock', { password: FAKE }))
    expect(client.sent.length).toBe(1)
  })
})

describe('unlock: the Mac unlock progress goes to native', () => {
  it('each unlock message is an unlock event with only the protocol fields', async () => {
    await loadPage()
    client.emit('unlock', { state: 'rate_limited', failures: 1, waitMs: 3000, reason: '', byPortty: false })
    client.emit('unlock', { state: 'refused', failures: 0, waitMs: 0, reason: 'caps_lock', byPortty: false })
    client.emit('unlock', { state: 'unlocked', failures: 0, waitMs: 0, reason: '', byPortty: true })
    expect(unlockEvents().map((m) => m.d)).toEqual([
      { state: 'rate_limited', failures: 1, waitMs: 3000, reason: '', byPortty: false },
      { state: 'refused', failures: 0, waitMs: 0, reason: 'caps_lock', byPortty: false },
      { state: 'unlocked', failures: 0, waitMs: 0, reason: '', byPortty: true },
    ])
  })

  it('a stopped client says nothing', async () => {
    await loadPage()
    const old = client
    receive(cmd('suspend'))
    old.emit('unlock', { state: 'failed', failures: 1, waitMs: 0, reason: '', byPortty: false })
    expect(unlockEvents()).toEqual([])
  })
})
