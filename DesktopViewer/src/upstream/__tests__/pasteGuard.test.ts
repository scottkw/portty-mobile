/**
 * 08-REVIEW WR-01: a paste must not stay in xterm's helper textarea. Real
 * xterm 6.0.0 in jsdom; jsdom runs no default action, so the browser's
 * insertFromPaste is modelled: the text lands in the textarea unless the
 * event's default was prevented.
 */
// Portty Mobile fork (UPSTREAM.md, ported tests): the viewer has no xterm and no TerminalPanel, so a bare textarea
// stands in for xterm's helper textarea, and the tests of xterm's own sending and of TerminalPanel's wiring are left out.
import { describe, it, expect, afterEach } from 'vitest'
import { guardPasteInsert } from '../pasteGuard'

const big = 'x'.repeat(5 * 1024 * 1024) + '\r' // 5 MB, as in V-05

let textarea: HTMLTextAreaElement | null = null
afterEach(() => { textarea?.remove(); textarea = null })

function openTerm(): { textarea: HTMLTextAreaElement } {
  textarea = document.body.appendChild(document.createElement('textarea'))
  return { textarea }
}

// Dispatch a paste as WebKit does, then apply its default insertion.
function paste(ta: HTMLTextAreaElement, text: string): ClipboardEvent {
  const ev = new Event('paste', { bubbles: true, cancelable: true }) as ClipboardEvent
  Object.defineProperty(ev, 'clipboardData', { value: { getData: (t: string) => (t === 'text/plain' ? text : '') } })
  ta.dispatchEvent(ev)
  if (!ev.defaultPrevented) ta.value += text
  return ev
}

describe('WR-01 guardPasteInsert', () => {
  it('without the guard the paste stays in the textarea (the bug)', () => {
    const t = openTerm()
    paste(t.textarea!, big)
    expect(t.textarea!.value.length).toBe(big.length)
  })

  it('leaves the textarea empty after a large paste', () => {
    const t = openTerm()
    const unguard = guardPasteInsert(t.textarea)
    const ev = paste(t.textarea!, big)
    expect(ev.defaultPrevented).toBe(true)
    expect(t.textarea!.value).toBe('')
    unguard()
    paste(t.textarea!, 'y')
    expect(t.textarea!.value).toBe('y') // removed
  })
})
