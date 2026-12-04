/**
 * Hardware keys from native's capture responder (CONTEXT D-14, D-15): each keyEvent command becomes a KeyboardEvent
 * dispatched on the detached textarea of the one createDesktopInput instance (createMouseInput's keyTarget), so the
 * Mac viewer's own key rules apply unchanged: codes and masks, a Cmd chord as a tap, release under Cmd, the heartbeat.
 * The web view itself never takes the keyboard. Key commands are never logged.
 */
import type { Inbox } from '../bridge/bridge'

const CODE = /^[A-Za-z0-9]{1,32}$/

export interface HardwareKeyDeps {
  /** The upstream instance's key target (never attached to the document). */
  target: EventTarget
  /** The current client is streaming; otherwise a key down is dropped silently. */
  live(): boolean
  /** The page's gate: false in View Only or while the Mac is locked, posting that notice when `notify`. */
  allowInput(notify: boolean): boolean
}

/** Registers native's keyEvent command; a malformed command is dropped. */
export function attachHardwareKeys(inbox: Inbox, deps: HardwareKeyDeps) {
  inbox.onCommand('keyEvent', (m) => {
    if (typeof m.code !== 'string' || !CODE.test(m.code) || typeof m.key !== 'string' || m.key.length > 32) return
    const down = m.down === true
    // A down in View Only or on a locked Mac shows why it did nothing; an up always reaches the encoder, which only
    // sends one for a key it holds.
    if (down && !(deps.live() && deps.allowInput(true))) return
    deps.target.dispatchEvent(
      new KeyboardEvent(down ? 'keydown' : 'keyup', {
        code: m.code,
        key: m.key,
        repeat: down && m.repeat === true,
        shiftKey: m.shift === true,
        ctrlKey: m.ctrl === true,
        altKey: m.alt === true,
        metaKey: m.meta === true,
        modifierCapsLock: m.caps === true,
        cancelable: true,
      }),
    )
  })
}
