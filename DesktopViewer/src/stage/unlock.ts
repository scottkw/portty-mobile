/**
 * Native's Unlock This Mac sheet (CONTEXT D-21). The password arrives once, as the `unlock` command's one argument, and
 * leaves once, as the Mac's binary unlock message (0x01, then UTF-8) on the input data channel, as the Mac viewer's
 * DesktopUnlockPanel sends it (v2.0.1). Nothing here stores, logs or echoes it; the byte array is zeroed after the send.
 */
import { encodeUnlock, zeroBytes } from '../upstream/unlockSecret'
import type { DesktopClient, DesktopUnlockMsg } from '../upstream/desktopClient'
import type { Inbox, PageMessage } from '../bridge/bridge'

/** The Mac's unlock progress for native: only the client's enums and bounded integers, never anything typed. */
export function unlockEvent(m: DesktopUnlockMsg): PageMessage {
  const { state, failures, waitMs, reason, byPortty } = m
  return { t: 'event', e: 'unlock', d: { state, failures, waitMs, reason, byPortty } }
}

// The Mac panel shows a send that could not go out with the same line as the Mac's own error state.
const NOT_SENT: DesktopUnlockMsg = { state: 'error', failures: 0, waitMs: 0, reason: '', byPortty: false }

/** Registers native's `unlock` {password} command. In DEBUG dry input (`dry()`) nothing is sent: the bytes are still
 * zeroed, the probe gets `unlock` (no length) and native hears the usual could-not-send. While `off()` (Demo Mode) a
 * password that arrives by mistake is dropped unread: nothing is sent, echoed or answered. */
export function attachUnlock(
  inbox: Inbox,
  client: () => DesktopClient | null,
  fire: (m: PageMessage) => void,
  dry: () => boolean = () => false,
  off: () => boolean = () => false,
) {
  inbox.onCommand('unlock', (m) => {
    const text = m.password
    // Off the parsed command at once; the local is the only reference left, and it ends with this call.
    delete m.password
    if (off()) return
    if (typeof text !== 'string' || text === '') return
    const bytes = encodeUnlock(text)
    let sent: boolean
    try {
      sent = dry() ? false : (client()?.sendUnlock(bytes) ?? false)
    } finally {
      zeroBytes(bytes)
    }
    if (dry()) fire({ t: 'event', e: 'inputProbe', d: { s: 'unlock' } })
    if (!sent) fire(unlockEvent(NOT_SENT))
  })
}
