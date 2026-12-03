import { afterEach, describe, expect, it, vi } from 'vitest'
import type * as Upstream from '../../upstream/desktopClient'

// A scripted client in place of the forked one: the tests emit its events and read the calls the page makes.
interface FakeClient {
  opts: Upstream.DesktopClientOptions
  handlers: Map<string, (v: unknown) => void>
  emit(e: string, v: unknown): void
  start: ReturnType<typeof vi.fn>
  stop: ReturnType<typeof vi.fn>
  wake: ReturnType<typeof vi.fn>
}
const made = vi.hoisted(() => [] as FakeClient[])
vi.mock('../../upstream/desktopClient', () => ({
  createDesktopClient: (opts: Upstream.DesktopClientOptions) => {
    const handlers = new Map<string, (v: unknown) => void>()
    const c: FakeClient = {
      opts,
      handlers,
      emit: (e, v) => handlers.get(e)?.(v),
      start: vi.fn(),
      stop: vi.fn(),
      wake: vi.fn(),
    }
    made.push(c)
    return {
      ...c,
      on: (e: string, cb: (v: unknown) => void) => {
        handlers.set(e, cb)
        return () => handlers.delete(e)
      },
    }
  },
}))

class FakePC extends EventTarget {
  iceConnectionState = 'new'
  close() {}
}

const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })

let raw: string[]
const events = (e: string) =>
  raw
    .map((s) => JSON.parse(s) as { t: string; e?: string; d?: unknown })
    .filter((m) => m.t === 'event' && m.e === e)
    .map((m) => m.d)
const sounds = () => events('sound') as { on: boolean; refused: boolean; unavailable: boolean }[]

/** A fresh page, connected: hello caps (audio offered unless told otherwise), then a stream with an audio track. */
async function loadPage({ audio = true, tracks = 1 } = {}) {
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
  const video = document.querySelector('video')!
  const client = made[0]
  client.emit('rights', { control: true, clipboard: true, surface: true })
  client.emit('caps', { audio, unlock: true })
  client.emit('track', { getAudioTracks: () => Array.from({ length: tracks }, () => ({})) })
  client.emit('status', { kind: 'streaming' })
  return { receive: window.porttyBridge!.receive, video, client }
}

const settle = () => new Promise((r) => setTimeout(r, 0))

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('chrome: sound', () => {
  it('unmute plays with sound; a reconnecting status mutes the element again and posts sound off', async () => {
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, video, client } = await loadPage()
    expect(video.muted).toBe(true)

    receive(cmd('unmute'))
    expect(video.muted).toBe(false)
    expect(play).toHaveBeenCalled()
    await settle()
    expect(sounds().at(-1)).toEqual({ on: true, refused: false, unavailable: false })

    client.emit('status', { kind: 'reconnecting' })
    expect(video.muted).toBe(true)
    expect(sounds().at(-1)).toEqual({ on: false, refused: false, unavailable: false })
  })

  it('every new client (resume) and every new peer connection starts muted', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, video } = await loadPage()
    receive(cmd('unmute'))
    await settle()
    expect(video.muted).toBe(false)

    receive(cmd('suspend'))
    const before = sounds().length
    receive(cmd('resume'))
    expect(made.length).toBe(2)
    expect(video.muted).toBe(true)
    expect(sounds().length).toBe(before + 1)
    expect(sounds().at(-1)?.on).toBe(false)

    // The same connection's unmute, then a new peer connection inside the client (an ICE restart or redial).
    made[1].emit('caps', { audio: true, unlock: false })
    receive(cmd('unmute'))
    await settle()
    expect(video.muted).toBe(false)
    made[1].opts.createPeerConnection!()
    expect(video.muted).toBe(true)
  })

  it('a play that settles after a reconnect does not report sound on', async () => {
    let resolve = () => {}
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockReturnValue(new Promise<void>((r) => (resolve = r)))
    const { receive, video, client } = await loadPage()
    receive(cmd('unmute'))
    client.emit('status', { kind: 'reconnecting' })
    resolve()
    await settle()
    expect(video.muted).toBe(true)
    expect(sounds().some((s) => s.on)).toBe(false)
  })

  it('a refused play posts refused, stays muted, and the next stage touch retries once', async () => {
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, video } = await loadPage()
    play.mockRejectedValueOnce(new Error('NotAllowedError'))
    receive(cmd('unmute'))
    await settle()
    expect(video.muted).toBe(true)
    expect(sounds().at(-1)).toEqual({ on: false, refused: true, unavailable: false })

    const calls = play.mock.calls.length
    document.body.dispatchEvent(new Event('pointerdown', { bubbles: true }))
    await settle()
    expect(play.mock.calls.length).toBe(calls + 1)
    expect(video.muted).toBe(false)
    expect(sounds().at(-1)?.on).toBe(true)

    // One retry only: a later touch does nothing to the sound.
    document.body.dispatchEvent(new Event('pointerdown', { bubbles: true }))
    expect(play.mock.calls.length).toBe(calls + 1)
  })

  it('no sound offered, or a stream with no audio track, answers unavailable and stays muted', async () => {
    const play = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    for (const opts of [{ audio: false }, { tracks: 0 }]) {
      const { receive, video } = await loadPage(opts)
      receive(cmd('unmute'))
      expect(video.muted).toBe(true)
      expect(sounds().at(-1)).toEqual({ on: false, refused: false, unavailable: true })
    }
    // The stage's own autoplay may call play; unmute itself never did.
    expect(play.mock.calls.length).toBeLessThanOrEqual(2)
  })

  it('mute mutes and posts sound off; rights carry the caps', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, video } = await loadPage()
    receive(cmd('unmute'))
    await settle()
    receive(cmd('mute'))
    expect(video.muted).toBe(true)
    expect(sounds().at(-1)?.on).toBe(false)
    expect(events('rights')).toEqual([{ control: true, clipboard: true, surface: true, unlock: true, audio: true }])
  })
})
