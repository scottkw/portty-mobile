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
  requestSurfaces: ReturnType<typeof vi.fn>
  selectSurface: ReturnType<typeof vi.fn>
  copyFromMac: ReturnType<typeof vi.fn>
  pasteToMac: ReturnType<typeof vi.fn>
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
      requestSurfaces: vi.fn(),
      selectSurface: vi.fn(),
      copyFromMac: vi.fn(),
      pasteToMac: vi.fn(),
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
  // Native answers ready with init, which starts the first client.
  window.porttyBridge!.receive(JSON.stringify({ v: 1, t: 'cmd', c: 'init', debug: false, mode: 'own' }))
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

describe('chrome: View Only and Control', () => {
  afterEach(() => vi.useRealTimers())

  it('starts in View Only; Control lets input through; View Only blocks it and says so at most once per 10 s', async () => {
    vi.useFakeTimers()
    const { createChrome } = await import('../chrome')
    const posted: unknown[] = []
    const chrome = createChrome(
      document,
      document.createElement('video'),
      (m) => posted.push(m),
      () => null,
    )
    const blocked = () => posted.filter((m) => (m as { e?: string }).e === 'inputBlocked')

    expect(chrome.allowInput()).toBe(false)
    chrome.setMode('control')
    expect(chrome.allowInput()).toBe(true)
    expect(blocked().length).toBe(1)

    chrome.setMode('view')
    expect(chrome.allowInput()).toBe(false)
    expect(chrome.allowInput()).toBe(false)
    vi.advanceTimersByTime(9_000)
    expect(chrome.allowInput()).toBe(false)
    // Still inside the first 10 s: dropped without a second word.
    expect(blocked()).toEqual([{ t: 'event', e: 'inputBlocked', d: { reason: 'viewOnly' } }])
    vi.advanceTimersByTime(1_000)
    chrome.allowInput()
    expect(blocked().length).toBe(2)

    // Anything but control is View Only.
    chrome.setMode('control')
    chrome.setMode('bogus')
    expect(chrome.allowInput()).toBe(false)
  })
})

describe('chrome: Show menu', () => {
  const list: Upstream.DesktopSurfacesMsg = {
    displays: [{ id: 1, name: 'Main Display', w: 1470, h: 956, main: true }],
    windows: [{ id: 4242, app: 'Terminal', title: 'zsh', name: 'Terminal — zsh' }],
  }

  it('surfaces answers with the list, or surfacesFailed when the client gives up (its 5 s timeout)', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    client.requestSurfaces.mockResolvedValueOnce(list)
    receive(cmd('surfaces'))
    await settle()
    expect(events('surfaces')).toEqual([
      { displays: [{ id: 1, name: 'Main Display' }], windows: [{ id: 4242, name: 'Terminal — zsh' }] },
    ])

    client.requestSurfaces.mockRejectedValueOnce(new Error('timeout'))
    receive(cmd('surfaces'))
    await settle()
    expect(events('surfacesFailed')).toEqual([{}])

    // No client (suspended): failed at once.
    receive(cmd('suspend'))
    receive(cmd('surfaces'))
    await settle()
    expect(events('surfacesFailed').length).toBe(2)
  })

  it('select passes a valid pick to the client and drops anything else', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    receive(cmd('select', { kind: 'window', id: 4242 }))
    receive(cmd('select', { kind: 'tab', id: 1 }))
    receive(cmd('select', { kind: 'display', id: '1' }))
    receive(cmd('select', { kind: 'display', id: 1.5 }))
    expect(client.selectSurface.mock.calls).toEqual([['window', 4242]])
  })

  it("forwards the Mac's surface and selectFailed, and nothing from a stopped client", async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    client.emit('surface', { e: 2, kind: 'window', id: 4242, name: 'Terminal — zsh', w: 800, h: 600, reason: '' })
    client.emit('selectFailed', { code: 'not_found' })
    expect(events('surface')).toEqual([{ kind: 'window', id: 4242, name: 'Terminal — zsh', reason: '' }])
    expect(events('selectFailed')).toEqual([{}])

    receive(cmd('suspend'))
    client.emit('selectFailed', { code: '' })
    expect(events('selectFailed').length).toBe(1)
  })
})

describe('chrome: clipboard', () => {
  const clips = () => events('clip')

  it('copyFromMac posts each client outcome under its native name; the text rides only in copied', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    const cases: [Upstream.ClipResult, object][] = [
      [
        { outcome: 'ok', text: 'from the Mac' },
        { op: 'copy', outcome: 'copied', text: 'from the Mac' },
      ],
      [
        { outcome: 'ok', text: '' },
        { op: 'copy', outcome: 'empty' },
      ],
      [{ outcome: 'empty' }, { op: 'copy', outcome: 'empty' }],
      [{ outcome: 'concealed' }, { op: 'copy', outcome: 'hidden' }],
      [{ outcome: 'waiting_approval' }, { op: 'copy', outcome: 'approval' }],
      [{ outcome: 'too_large' }, { op: 'copy', outcome: 'tooLarge' }],
      [{ outcome: 'failed' }, { op: 'copy', outcome: 'failed' }],
      [{ outcome: 'forbidden' }, { op: 'copy', outcome: 'failed' }],
      [{ outcome: 'busy' }, { op: 'copy', outcome: 'failed' }],
    ]
    for (const [result, event] of cases) {
      client.copyFromMac.mockResolvedValueOnce(result)
      receive(cmd('copyFromMac'))
      await settle()
      expect(clips().at(-1)).toEqual(event)
    }
    expect(client.copyFromMac).toHaveBeenCalledTimes(cases.length)
  })

  it('a second transfer while one runs is refused: one client call, one outcome', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    let finish: (r: Upstream.ClipResult) => void = () => {}
    client.copyFromMac.mockReturnValueOnce(new Promise<Upstream.ClipResult>((r) => (finish = r)))
    receive(cmd('copyFromMac'))
    receive(cmd('copyFromMac'))
    expect(client.copyFromMac).toHaveBeenCalledTimes(1)
    expect(clips()).toEqual([])
    finish({ outcome: 'empty' })
    await settle()
    expect(clips()).toEqual([{ op: 'copy', outcome: 'empty' }])

    // Done: the next tap runs again.
    client.copyFromMac.mockResolvedValueOnce({ outcome: 'empty' })
    receive(cmd('copyFromMac'))
    await settle()
    expect(client.copyFromMac).toHaveBeenCalledTimes(2)
  })

  it('no client (suspended) is failed at once; nothing copies on load', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    expect(client.copyFromMac).not.toHaveBeenCalled()
    expect(clips()).toEqual([])
    receive(cmd('suspend'))
    receive(cmd('copyFromMac'))
    expect(clips()).toEqual([{ op: 'copy', outcome: 'failed' }])
  })

  it('pasteToMac in Control hands the text to the client and posts each outcome under its native name', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    receive(cmd('mode', { mode: 'control' }))
    const cases: [Upstream.ClipOutcome, string][] = [
      ['ok', 'sent'],
      ['empty', 'empty'],
      ['too_large', 'tooLarge'],
      ['failed', 'failed'],
      ['forbidden', 'failed'],
      ['busy', 'failed'],
    ]
    for (const [outcome, name] of cases) {
      client.pasteToMac.mockResolvedValueOnce({ outcome })
      receive(cmd('pasteToMac', { text: 'to the Mac' }))
      await settle()
      expect(clips().at(-1)).toEqual({ op: 'paste', outcome: name })
    }
    expect(client.pasteToMac.mock.calls).toEqual(cases.map(() => ['to the Mac']))
  })

  it('pasteToMac is refused in View Only and for a non-string, without reaching the client', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    receive(cmd('pasteToMac', { text: 'to the Mac' }))
    expect(clips()).toEqual([{ op: 'paste', outcome: 'failed' }])
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('pasteToMac', { text: 42 }))
    receive(cmd('pasteToMac', {}))
    expect(clips().length).toBe(3)
    expect(client.pasteToMac).not.toHaveBeenCalled()
  })

  it('a paste while a copy runs is refused: one transfer at a time', async () => {
    vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
    const { receive, client } = await loadPage()
    receive(cmd('mode', { mode: 'control' }))
    let finish: (r: Upstream.ClipResult) => void = () => {}
    client.copyFromMac.mockReturnValueOnce(new Promise<Upstream.ClipResult>((r) => (finish = r)))
    receive(cmd('copyFromMac'))
    receive(cmd('pasteToMac', { text: 'to the Mac' }))
    expect(client.pasteToMac).not.toHaveBeenCalled()
    finish({ outcome: 'ok', text: 'x' })
    await settle()
    expect(clips()).toEqual([{ op: 'copy', outcome: 'copied', text: 'x' }])
  })
})
