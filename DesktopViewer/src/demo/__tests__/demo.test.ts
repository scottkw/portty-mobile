import { afterEach, describe, expect, it, vi } from 'vitest'
import type * as Demo from '../demoClient'
import { createDemoClient, DEMO_SURFACES, type DemoClient, type DemoDeps } from '../demoClient'
import { DEMO_TEXT_MAX } from '../demoSurface'
import type { DesktopEvents } from '../../upstream/desktopClient'

// Every demo client main.ts makes (the real one), so page tests can read its demoState.
const made = vi.hoisted(() => [] as (Demo.DemoClient & { stop: ReturnType<typeof vi.fn> })[])
vi.mock('../demoClient', async (importOriginal) => {
  const real = await importOriginal<typeof Demo>()
  return {
    ...real,
    createDemoClient: (deps?: Demo.DemoDeps) => {
      const c = real.createDemoClient(deps)
      const w = { ...c, stop: vi.fn(c.stop) }
      made.push(w)
      return w
    },
  }
})

/** A 2D context that does nothing but record the text it draws. */
function fakeContext(texts: string[] = []): CanvasRenderingContext2D {
  return new Proxy({} as Record<string | symbol, unknown>, {
    get: (_t, k) => {
      if (k === 'measureText') return () => ({ width: 0 })
      if (k === 'createLinearGradient') return () => ({ addColorStop() {} })
      if (k === 'fillText') return (s: string) => texts.push(s)
      return () => {}
    },
    set: () => true,
  }) as unknown as CanvasRenderingContext2D
}

interface Harness {
  client: DemoClient
  texts: string[]
  tick: () => void
  tracks: { stop: ReturnType<typeof vi.fn> }[]
  cleared: unknown[]
  events: { e: keyof DesktopEvents; v: unknown }[]
  now: { t: Date }
}

const ALL_EVENTS: (keyof DesktopEvents)[] = [
  'track',
  'state',
  'status',
  'rights',
  'caps',
  'input',
  'unlock',
  'surface',
  'selectFailed',
  'cursor',
]

function harness(): Harness {
  const texts: string[] = []
  const tracks = [{ stop: vi.fn() }]
  const cleared: unknown[] = []
  let tickFn = () => {}
  const now = { t: new Date(2026, 0, 2, 9, 41, 7) }
  const deps: DemoDeps = {
    canvas: () =>
      ({
        width: 0,
        height: 0,
        getContext: () => fakeContext(texts),
        captureStream: () => ({ getTracks: () => tracks }),
      }) as unknown as HTMLCanvasElement,
    now: () => now.t,
    setInterval: (fn) => {
      tickFn = fn
      return 42
    },
    clearInterval: (id) => cleared.push(id),
  }
  const client = createDemoClient(deps)
  const events: Harness['events'] = []
  for (const e of ALL_EVENTS) client.on(e, (v) => events.push({ e, v }))
  client.start()
  return { client, texts, tick: () => tickFn(), tracks, cleared, events, now }
}

const flush = () => new Promise<void>((r) => queueMicrotask(r))
const key = (code: string, d: boolean, k = code) => ({ t: 'key', code, d, r: false, m: 0, caps: false, k, ts: 0 })

describe('demo client', () => {
  it('starts streaming at once with control, unlock and no sound, on Display 1, with a canvas track', () => {
    const { events } = harness()
    const names = events.map((x) => x.e)
    expect(names).toEqual(['status', 'rights', 'caps', 'surface', 'input', 'state', 'track'])
    expect(events[0].v).toEqual({ kind: 'streaming' })
    expect(events[1].v).toEqual({ control: true, clipboard: true, surface: true })
    expect(events[2].v).toEqual({ audio: false, unlock: true })
    expect(events[3].v).toMatchObject({ e: 1, kind: 'display', id: 1, name: 'Display 1', reason: '' })
    expect(events[5].v).toEqual({ state: 'streaming', viewers: 1, locked: false })
  })

  it('a move places the pointer; a press and release count one click, drawn as "Clicks: 1"', () => {
    const { client, texts } = harness()
    client.sendInput({ t: 'move', x: 0.25, y: 0.75, e: 1 })
    expect(client.demoState().pointer).toEqual({ x: 0.25, y: 0.75 })
    client.sendInput({ t: 'btn', b: 0, d: true, x: 0.3, y: 0.4, e: 1, ts: 0 })
    expect(client.demoState().clicks).toBe(0)
    client.sendInput({ t: 'btn', b: 0, d: false, x: 0.3, y: 0.4, e: 1, ts: 0 })
    expect(client.demoState()).toMatchObject({ clicks: 1, pointer: { x: 0.3, y: 0.4 } })
    expect(texts).toContain('Clicks: 1')
    // A release with no press counts nothing.
    client.sendInput({ t: 'btn', b: 0, d: false, x: 0.3, y: 0.4, e: 1, ts: 0 })
    expect(client.demoState().clicks).toBe(1)
  })

  it('a relative move answers with the pointer report, after the send (as the Mac does)', async () => {
    const { client, events } = harness()
    client.sendInput({ t: 'rmove', dx: 0.1, dy: -0.6, e: 1 }, true)
    expect(events.some((x) => x.e === 'cursor')).toBe(false)
    await flush()
    const cursor = events.filter((x) => x.e === 'cursor').map((x) => x.v)
    expect(cursor).toEqual([{ x: 0.6, y: 0, e: 1 }])
  })

  it('text appends, Backspace removes one character, Enter adds a newline; key ups do nothing', () => {
    const { client, texts } = harness()
    client.sendInput({ t: 'text', s: 'ab' })
    expect(client.demoState().text).toBe('ab')
    client.sendInput(key('Backspace', true))
    client.sendInput(key('Backspace', false))
    expect(client.demoState().text).toBe('a')
    client.sendInput(key('Enter', true))
    client.sendInput(key('KeyC', true, 'c'))
    expect(client.demoState().text).toBe('a\nc')
    expect(texts).toContain('a')
    expect(texts).toContain('c')
  })

  it('keeps only the newest typed characters', () => {
    const { client } = harness()
    client.sendInput({ t: 'text', s: 'x'.repeat(DEMO_TEXT_MAX) + 'yz' })
    const text = client.demoState().text
    expect(text.length).toBe(DEMO_TEXT_MAX)
    expect(text.endsWith('yz')).toBe(true)
  })

  it('offers Display 1, Display 2 and the Sample window; a pick switches and reports the new surface', async () => {
    const { client, events } = harness()
    await expect(client.requestSurfaces()).resolves.toEqual(DEMO_SURFACES)
    expect(DEMO_SURFACES.displays.map((d) => d.name)).toEqual(['Display 1', 'Display 2'])
    expect(DEMO_SURFACES.windows.map((w) => w.name)).toEqual(['Sample window'])

    client.selectSurface('display', 2)
    expect(client.demoState().display).toBe(2)
    expect(client.currentEpoch()).toBe(2)
    await flush()
    expect(events.at(-1)).toEqual({
      e: 'surface',
      v: { e: 2, kind: 'display', id: 2, name: 'Display 2', w: 1440, h: 900, reason: '' },
    })

    client.selectSurface('window', 1)
    await flush()
    expect(client.demoState().surface).toEqual({ kind: 'window', id: 1 })
    expect(events.at(-1)?.v).toMatchObject({ kind: 'window', name: 'Sample window', e: 3 })

    client.selectSurface('display', 9)
    await flush()
    expect(events.at(-1)).toEqual({ e: 'selectFailed', v: { code: 'not_found' } })
    expect(client.demoState().surface).toEqual({ kind: 'window', id: 1 })
  })

  it('the Lock Screen chord locks; input is ignored while locked; demo unlock clears it as unlocked by Portty', () => {
    const { client, events } = harness()
    for (const c of ['ControlLeft', 'MetaLeft', 'KeyQ']) client.sendInput(key(c, true))
    expect(client.demoState().locked).toBe(true)
    expect(events.at(-1)).toEqual({ e: 'state', v: { state: 'locked', viewers: 1, locked: true } })

    client.sendInput({ t: 'text', s: 'secret' })
    client.sendInput({ t: 'btn', b: 0, d: true, x: 0.5, y: 0.5, e: 1, ts: 0 })
    client.sendInput({ t: 'btn', b: 0, d: false, x: 0.5, y: 0.5, e: 1, ts: 0 })
    expect(client.demoState()).toMatchObject({ text: '', clicks: 0 })
    expect(client.sendUnlock(new Uint8Array([1, 2]))).toBe(false)

    client.unlock()
    expect(client.demoState().locked).toBe(false)
    expect(events.slice(-2)).toEqual([
      { e: 'unlock', v: { state: 'unlocked', failures: 0, waitMs: 0, reason: '', byPortty: true } },
      { e: 'state', v: { state: 'streaming', viewers: 1, locked: false } },
    ])
  })

  it('Q without both Ctrl and Cmd is just typing', () => {
    const { client } = harness()
    client.sendInput(key('ControlLeft', true))
    client.sendInput(key('ControlLeft', false))
    client.sendInput(key('KeyQ', true, 'q'))
    expect(client.demoState()).toMatchObject({ locked: false, text: 'q' })
  })

  it('the clock redraws on the injected tick; stop ends drawing, the track and input', () => {
    const { client, texts, tick, tracks, cleared, now } = harness()
    expect(texts).toContain('09:41:07')
    now.t = new Date(2026, 0, 2, 9, 41, 8)
    tick()
    expect(texts).toContain('09:41:08')
    client.stop()
    expect(cleared).toEqual([42])
    expect(tracks[0].stop).toHaveBeenCalled()
    expect(client.sendInput({ t: 'text', s: 'z' })).toBe(false)
    expect(client.demoState().text).toBe('')
  })
})

// The page in demo mode, against a fake native that records every message.
const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })
let raw: string[]
const msgs = () => raw.map((s) => JSON.parse(s) as Record<string, unknown>)

async function loadDemoPage() {
  vi.resetModules()
  made.length = 0
  raw = []
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(
    () => fakeContext() as unknown as ReturnType<HTMLCanvasElement['getContext']>,
  )
  window.webkit = {
    messageHandlers: {
      portty: {
        postMessage: async (s: string) => {
          raw.push(s)
          return undefined
        },
      },
    },
  }
  await import('../../main')
  const receive = window.porttyBridge!.receive
  receive(cmd('init', { debug: false, mode: 'demo' }))
  return receive
}

afterEach(() => {
  window.porttyBridge?.receive(cmd('suspend'))
  vi.restoreAllMocks()
})

describe('page in demo mode', () => {
  it('posts nothing of the signal family or check, and gives native one rights event with unlock', async () => {
    const receive = await loadDemoPage()
    expect(made.length).toBe(1)
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('text', { s: 'hi' }))
    receive(cmd('surfaces'))
    receive(cmd('select', { kind: 'display', id: 2 }))
    receive(cmd('chord', { codes: ['ControlLeft', 'MetaLeft', 'KeyQ'] }))
    receive(cmd('demoUnlock'))
    await flush()
    await flush()
    const types = msgs().map((m) => m.t)
    for (const t of ['signal.open', 'signal.send', 'signal.close', 'check', 'beforeRedial'])
      expect(types).not.toContain(t)
    const rights = msgs().filter((m) => m.e === 'rights')
    expect(rights).toEqual([
      {
        v: 1,
        t: 'event',
        e: 'rights',
        d: { control: true, clipboard: true, surface: true, unlock: true, audio: false },
      },
    ])
    expect(made[0].demoState()).toMatchObject({ text: 'hi', display: 2, locked: false })
  })

  it('in View Only, typing changes nothing; in Control it lands', async () => {
    const receive = await loadDemoPage()
    receive(cmd('mode', { mode: 'view' }))
    receive(cmd('text', { s: 'no' }))
    receive(cmd('key', { code: 'Enter' }))
    expect(made[0].demoState().text).toBe('')
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('text', { s: 'yes' }))
    expect(made[0].demoState().text).toBe('yes')
  })

  it('drops a password sent by mistake: nothing posted carries it and the lock stays', async () => {
    const receive = await loadDemoPage()
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('chord', { codes: ['ControlLeft', 'MetaLeft', 'KeyQ'] }))
    expect(made[0].demoState().locked).toBe(true)
    raw = []
    receive(cmd('unlock', { password: 'demo-secret-7f' }))
    await flush()
    expect(raw.join('')).not.toContain('demo-secret-7f')
    expect(raw).toEqual([])
    expect(made[0].demoState().locked).toBe(true)
    receive(cmd('demoUnlock'))
    expect(made[0].demoState().locked).toBe(false)
    expect(msgs().find((m) => m.e === 'unlock')).toMatchObject({ d: { state: 'unlocked', byPortty: true } })
  })

  it('suspend then resume builds a new demo client and never reuses the stopped one', async () => {
    const receive = await loadDemoPage()
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('text', { s: 'old' }))
    receive(cmd('suspend'))
    expect(made[0].stop).toHaveBeenCalledTimes(1)
    receive(cmd('resume'))
    expect(made.length).toBe(2)
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('text', { s: 'new' }))
    expect(made[0].demoState().text).toBe('old')
    expect(made[1].demoState().text).toBe('new')
  })
})
