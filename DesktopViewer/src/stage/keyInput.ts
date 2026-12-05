/**
 * Native's soft keyboard and key row (CONTEXT D-13): native sends the small commands text {s, mods?}, key {code, mods?}
 * and chord {codes}; this file turns them into the Mac's input messages through the same createPhoneInput instance the
 * touch layer uses, exactly as the Mac's iPhone viewer does (DesktopPhoneLayer.tsx sendKey and typeText, v2.0.1).
 * The encoder stays here: native never builds an input frame (RESEARCH Finding 9).
 */
import type { PhoneInput } from '../upstream/desktopPhoneInput'
import type { Inbox } from '../bridge/bridge'

// The armed modifiers native may send, in the order they go down (DesktopPhoneLayer.tsx MODIFIER_CODES).
const MODIFIERS = ['ControlLeft', 'AltLeft', 'MetaLeft']
const CODE = /^[A-Za-z0-9]{1,32}$/
// The Mac's hello shortcuts carry up to 6 codes per chord (bridge.ts helloShortcuts, ViewerEvent.swift).
const MAX_CHORD = 6

const PUNCTUATION: Record<string, string> = {
  ' ': 'Space',
  '-': 'Minus',
  '=': 'Equal',
  '[': 'BracketLeft',
  ']': 'BracketRight',
  '\\': 'Backslash',
  ';': 'Semicolon',
  "'": 'Quote',
  ',': 'Comma',
  '.': 'Period',
  '/': 'Slash',
  '`': 'Backquote',
}

// shortcut: shifted punctuation and non-ASCII have no code here and go as text with the modifier dropped (the Mac
// viewer's own limit, DesktopPhoneLayer.tsx keyFor); upgrade when a device row needs Cmd+Shift+symbol.
function keyFor(ch: string): { code: string; shift: boolean } | null {
  if (/^[a-z]$/.test(ch)) return { code: `Key${ch.toUpperCase()}`, shift: false }
  if (/^[A-Z]$/.test(ch)) return { code: `Key${ch}`, shift: true }
  if (/^[0-9]$/.test(ch)) return { code: `Digit${ch}`, shift: false }
  const code = PUNCTUATION[ch]
  return code ? { code, shift: false } : null
}

export interface KeyInputDeps {
  /** The touch layer's phone input (shared heartbeat and release state). */
  pi: PhoneInput
  /** The current client is streaming; otherwise keys are dropped silently. */
  live(): boolean
  /** The page's gate: false in View Only or while the Mac is locked, posting that notice when `notify`. */
  allowInput(notify: boolean): boolean
}

export interface KeyInput {
  /** One key tap carrying the armed modifiers, as a chord of them and the key. */
  key(code: string, mods: string[]): void
  /** Typed text; with modifiers armed the first character goes as a chord (Cmd then v is Cmd+V), the rest as text. */
  text(s: string, mods: string[]): void
  /** Send Keys: the codes unchanged, down in order and up in reverse. */
  chord(codes: string[]): void
}

export function createKeyInput(deps: KeyInputDeps): KeyInput {
  const { pi } = deps
  // A key in View Only or on a locked Mac shows why it did nothing (UI-SPEC Toasts); not streaming drops it silently.
  const open = () => deps.live() && deps.allowInput(true)
  return {
    key(code, mods) {
      if (!open()) return
      if (mods.length > 0) pi.chord([...mods, code])
      else pi.keyTap(code, 0)
    },
    text(s, mods) {
      if (s === '' || !open()) return
      let rest = s
      if (mods.length > 0) {
        const [first] = Array.from(s)
        rest = s.slice(first.length)
        const k = keyFor(first)
        if (k) pi.chord([...mods, ...(k.shift ? ['ShiftLeft'] : []), k.code])
        else pi.text(first)
      }
      if (rest !== '') pi.text(rest)
    },
    chord(codes) {
      if (open()) pi.chord(codes)
    },
  }
}

/** Armed modifiers from native: known codes only, each once, in the order they go down. */
const modsOf = (v: unknown): string[] => (Array.isArray(v) ? MODIFIERS.filter((m) => v.includes(m)) : [])
const isCode = (v: unknown): v is string => typeof v === 'string' && CODE.test(v)

/** Registers native's text, key and chord commands; a malformed command is dropped. */
export function attachKeyCommands(inbox: Inbox, keys: KeyInput) {
  inbox.onCommand('text', (m) => {
    if (typeof m.s === 'string') keys.text(m.s, modsOf(m.mods))
  })
  inbox.onCommand('key', (m) => {
    if (isCode(m.code)) keys.key(m.code, modsOf(m.mods))
  })
  inbox.onCommand('chord', (m) => {
    const codes = m.codes
    if (Array.isArray(codes) && codes.length > 0 && codes.length <= MAX_CHORD && codes.every(isCode)) keys.chord(codes)
  })
}
