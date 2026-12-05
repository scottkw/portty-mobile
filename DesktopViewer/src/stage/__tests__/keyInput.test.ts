import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// The page with a scripted client in place of the forked one; its sendInput is the fake data channel.
interface FakeClient {
  handlers: Map<string, Set<(v: unknown) => void>>
  emit(e: string, v: unknown): void
  wire: string[]
}
const made = vi.hoisted(() => [] as FakeClient[])
vi.mock('../../upstream/desktopClient', () => ({
  createDesktopClient: () => {
    const handlers = new Map<string, Set<(v: unknown) => void>>()
    const c: FakeClient = { handlers, emit: (e, v) => handlers.get(e)?.forEach((h) => h(v)), wire: [] }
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
      sendInput: (msg: object) => {
        c.wire.push(JSON.stringify(msg))
        return true
      },
      currentEpoch: () => 1,
    }
  },
}))

class FakePC extends EventTarget {
  iceConnectionState = 'new'
  close() {}
}

/** The frozen input vectors (vendored byte-identical from the Mac's v2.0.1 testdata), by name. */
const vectors = new Map(
  readFileSync(
    resolve(__dirname, '../../../../PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1/input-v1.jsonl'),
    'utf8',
  )
    .trim()
    .split('\n')
    .map((line) => JSON.parse(line) as { name: string; wire: Record<string, unknown> })
    .map((v) => [v.name, v.wire]),
)
const vector = (name: string, patch: Record<string, unknown> = {}) =>
  JSON.stringify({ ...vectors.get(name)!, ...patch })
/** A key message as the vectors encode it; the phone sends the code as `k` for every non-modifier key. */
const keyMsg = (code: string, d: boolean, m: number, k = code) => vector('key-a-down', { code, d, m, k, ts: 3000 })

const cmd = (c: string, extra: object = {}) => JSON.stringify({ v: 1, t: 'cmd', c, ...extra })
let raw: string[]
const blocked = () =>
  raw
    .map((s) => JSON.parse(s) as { t: string; e?: string; d?: { reason: string } })
    .filter((m) => m.t === 'event' && m.e === 'inputBlocked')
    .map((m) => m.d!.reason)

let client: FakeClient
let receive: (json: string) => void

/** A fresh page, streaming, in `mode`, at performance.now() 3000 (the key vectors' ts). */
async function loadPage({ mode = 'control', streaming = true } = {}) {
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
  client.emit('caps', { audio: false, unlock: false })
  if (streaming) client.emit('status', { kind: 'streaming' })
  receive(cmd('mode', { mode }))
  vi.advanceTimersByTime(3000 - performance.now())
  client.wire.length = 0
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

describe('keyInput: text and keys from the soft keyboard', () => {
  it('text "ab" is one text frame, the text encoding of the vectors', async () => {
    await loadPage()
    receive(cmd('text', { s: 'ab' }))
    expect(client.wire).toEqual([vector('text-accent', { s: 'ab' })])
  })

  it('text longer than 1 KiB goes in pieces of at most 1024 bytes (splitText)', async () => {
    await loadPage()
    receive(cmd('text', { s: 'a'.repeat(1500) }))
    expect(client.wire.map((w) => (JSON.parse(w) as { s: string }).s.length)).toEqual([1024, 476])
  })

  it('Backspace and Enter are complete key taps', async () => {
    await loadPage()
    receive(cmd('key', { code: 'Backspace' }))
    receive(cmd('key', { code: 'Enter' }))
    expect(client.wire).toEqual([
      keyMsg('Backspace', true, 0),
      keyMsg('Backspace', false, 0),
      keyMsg('Enter', true, 0),
      keyMsg('Enter', false, 0),
    ])
  })

  it('View Only sends nothing and posts the View Only notice', async () => {
    await loadPage({ mode: 'view' })
    receive(cmd('text', { s: 'ab' }))
    receive(cmd('key', { code: 'Backspace' }))
    expect(client.wire).toEqual([])
    expect(blocked()).toEqual(['viewOnly'])
  })

  it('a locked Mac sends nothing and posts the locked notice', async () => {
    await loadPage()
    client.emit('state', { state: 'locked', locked: true })
    receive(cmd('key', { code: 'Enter' }))
    expect(client.wire).toEqual([])
    expect(blocked()).toEqual(['locked'])
  })

  it('not streaming drops keys silently', async () => {
    await loadPage({ streaming: false })
    receive(cmd('text', { s: 'ab' }))
    expect(client.wire).toEqual([])
    expect(blocked()).toEqual([])
  })
})

describe('keyInput: armed modifiers', () => {
  it('Cmd armed then "v" sends the Cmd+V chord, modifiers down first and up last', async () => {
    await loadPage()
    receive(cmd('text', { s: 'v', mods: ['MetaLeft'] }))
    expect(client.wire).toEqual([
      vector('key-meta-down', { ts: 3000 }),
      keyMsg('KeyV', true, 8),
      keyMsg('KeyV', false, 8),
      keyMsg('MetaLeft', false, 0, 'Meta'),
    ])
  })

  it('an armed capital adds Shift; only the first character is a chord, the rest is text', async () => {
    await loadPage()
    receive(cmd('text', { s: 'Vx', mods: ['ControlLeft'] }))
    expect(client.wire).toEqual([
      keyMsg('ControlLeft', true, 2, 'Control'),
      keyMsg('ShiftLeft', true, 3, 'Shift'),
      keyMsg('KeyV', true, 3),
      keyMsg('KeyV', false, 3),
      keyMsg('ShiftLeft', false, 2, 'Shift'),
      keyMsg('ControlLeft', false, 0, 'Control'),
      vector('text-accent', { s: 'x' }),
    ])
  })

  it('a key with Ctrl and Opt armed goes as one chord in the Mac viewer order', async () => {
    await loadPage()
    // Native's order does not matter: the page puts them down Control, Alt, Meta.
    receive(cmd('key', { code: 'ArrowLeft', mods: ['AltLeft', 'ControlLeft'] }))
    expect(client.wire).toEqual([
      keyMsg('ControlLeft', true, 2, 'Control'),
      keyMsg('AltLeft', true, 6, 'Alt'),
      keyMsg('ArrowLeft', true, 6),
      keyMsg('ArrowLeft', false, 6),
      keyMsg('AltLeft', false, 2, 'Alt'),
      keyMsg('ControlLeft', false, 0, 'Control'),
    ])
  })

  it('malformed commands are dropped and unknown modifiers ignored', async () => {
    await loadPage()
    receive(cmd('key', { code: 'Key A' }))
    receive(cmd('key', {}))
    receive(cmd('text', { s: 5 }))
    receive(cmd('key', { code: 'Tab', mods: ['ShiftRight', 'Hyper'] }))
    expect(client.wire).toEqual([keyMsg('Tab', true, 0), keyMsg('Tab', false, 0)])
  })
})

describe('keyInput: Send Keys chords', () => {
  it('Mission Control goes down with a growing mask and up in reverse, as createPhoneInput.chord does', async () => {
    await loadPage()
    receive(cmd('chord', { codes: ['ControlLeft', 'ArrowUp'] }))
    expect(client.wire).toEqual([
      keyMsg('ControlLeft', true, 2, 'Control'),
      keyMsg('ArrowUp', true, 2),
      keyMsg('ArrowUp', false, 2),
      keyMsg('ControlLeft', false, 0, 'Control'),
    ])
  })

  it('Lock Screen sends Ctrl+Cmd+Q with the codes unchanged', async () => {
    await loadPage()
    receive(cmd('chord', { codes: ['ControlLeft', 'MetaLeft', 'KeyQ'] }))
    expect(client.wire).toEqual([
      keyMsg('ControlLeft', true, 2, 'Control'),
      vector('key-meta-down', { m: 10, ts: 3000 }),
      keyMsg('KeyQ', true, 10),
      keyMsg('KeyQ', false, 10),
      keyMsg('MetaLeft', false, 2, 'Meta'),
      keyMsg('ControlLeft', false, 0, 'Control'),
    ])
  })

  // The Mac's hello shortcuts allow up to 6 codes per chord; every code goes down in order and up in reverse.
  const masks = { ControlLeft: 2, AltLeft: 4, ShiftLeft: 1, MetaLeft: 8 } as Record<string, number>
  const names = { ControlLeft: 'Control', AltLeft: 'Alt', ShiftLeft: 'Shift', MetaLeft: 'Meta' } as Record<
    string,
    string
  >
  const chordWire = (codes: string[]) => {
    let m = 0
    const down = codes.map((c) => keyMsg(c, true, (m |= masks[c] ?? 0), names[c]))
    const up = [...codes].reverse().map((c) => keyMsg(c, false, (m &= ~(masks[c] ?? 0)), names[c]))
    return [...down, ...up]
  }

  it.each([
    ['5', ['ControlLeft', 'AltLeft', 'ShiftLeft', 'MetaLeft', 'KeyA']],
    ['6', ['ControlLeft', 'AltLeft', 'ShiftLeft', 'MetaLeft', 'KeyA', 'KeyB']],
  ])('a %s-key chord from the Mac is sent', async (_n, codes) => {
    await loadPage()
    receive(cmd('chord', { codes }))
    expect(client.wire).toEqual(chordWire(codes))
    expect(client.wire).toHaveLength(codes.length * 2)
  })

  it('a chord in View Only or on a locked Mac sends nothing', async () => {
    await loadPage({ mode: 'view' })
    receive(cmd('chord', { codes: ['MetaLeft', 'Tab'] }))
    client.emit('state', { state: 'locked', locked: true })
    receive(cmd('mode', { mode: 'control' }))
    receive(cmd('chord', { codes: ['MetaLeft', 'Tab'] }))
    expect(client.wire).toEqual([])
    expect(blocked()).toEqual(['viewOnly', 'locked'])
  })

  it('a malformed chord is dropped', async () => {
    await loadPage()
    receive(cmd('chord', { codes: [] }))
    receive(cmd('chord', { codes: 'MetaLeft' }))
    receive(cmd('chord', { codes: ['ControlLeft', 'AltLeft', 'ShiftLeft', 'MetaLeft', 'KeyA', 'KeyB', 'KeyC'] }))
    receive(cmd('chord', { codes: ['MetaLeft', 7] }))
    expect(client.wire).toEqual([])
  })
})
