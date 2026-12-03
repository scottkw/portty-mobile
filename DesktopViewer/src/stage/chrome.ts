/**
 * The page side of the native chrome (CONTEXT D-12): native owns every button and sends small commands; this file
 * carries them out on the stage and answers with events.
 *
 * Sound never outlives a connection (CONTEXT D-18, RESEARCH Pitfall 8): main.ts calls remute() for every new client,
 * every connecting or reconnecting status and every new peer connection. The Mac viewer's "drop the sound and try once
 * more" path is not used, because the sound is already off before any play.
 */
import type { PageMessage } from '../bridge/bridge'
import type { DesktopClient } from '../upstream/desktopClient'

/** The View Only toast shows at most this often (UI-SPEC Toasts). */
export const BLOCKED_NOTICE_MS = 10_000

export interface Chrome {
  /** Mutes and tells native. */
  remute(): void
  unmute(): void
  mute(): void
  /** The hello offered sound (caps.audio). */
  setAudio(offered: boolean): void
  /** Native's mode command; anything but control is View Only. */
  setMode(mode: unknown): void
  /** The stage input layer (plan 03-12) asks before it sends anything: false in View Only (CONTEXT D-20). */
  allowInput(): boolean
  /** The Show menu opened: answers surfaces or surfacesFailed (the client's own 5 s timeout). */
  surfaces(): void
  /** A pick from the Show menu; the Mac answers with a surface or selectFailed event. */
  select(kind: unknown, id: unknown): void
}

export function createChrome(
  doc: Document,
  video: HTMLVideoElement,
  fire: (m: PageMessage) => void,
  client: () => DesktopClient | null,
): Chrome {
  let audio = false
  // View Only until native says Control, which it does only after a hello that grants it.
  let viewOnly = true
  let blockedAt = -Infinity
  let retry = false
  // Bumped by every mute, so a play() that settles after a reconnect cannot report sound on.
  let gen = 0
  const sound = (on: boolean, refused = false, unavailable = false) =>
    fire({ t: 'event', e: 'sound', d: { on, refused, unavailable } })

  const mute = () => {
    gen++
    retry = false
    video.muted = true
    sound(false)
  }

  function unmute() {
    retry = false
    const stream = video.srcObject as MediaStream | null
    if (!audio || !stream || stream.getAudioTracks().length === 0) return sound(false, false, true)
    const g = ++gen
    // Unmuted and played inside native's call: WebKit runs it as the tap's user gesture (RESEARCH A5).
    video.muted = false
    const refused = () => {
      if (g !== gen) return
      video.muted = true
      retry = true
      sound(false, true)
    }
    try {
      void Promise.resolve(video.play()).then(() => {
        if (g === gen) sound(true)
      }, refused)
    } catch {
      refused()
    }
  }

  // If WebKit refused the native tap, the next touch on the stage tries once more: an in-page gesture it honours.
  // The touch still does whatever it normally does.
  doc.addEventListener(
    'pointerdown',
    () => {
      if (retry) unmute()
    },
    true,
  )

  return {
    remute: mute,
    unmute,
    mute,
    setAudio: (offered) => {
      audio = offered
    },
    setMode: (mode) => {
      viewOnly = mode !== 'control'
    },
    allowInput: () => {
      if (!viewOnly) return true
      if (Date.now() - blockedAt >= BLOCKED_NOTICE_MS) {
        blockedAt = Date.now()
        fire({ t: 'event', e: 'inputBlocked', d: { reason: 'viewOnly' } })
      }
      return false
    },
    surfaces: () => {
      const c = client()
      if (!c) return fire({ t: 'event', e: 'surfacesFailed', d: {} })
      c.requestSurfaces().then(
        ({ displays, windows }) =>
          fire({
            t: 'event',
            e: 'surfaces',
            d: {
              displays: displays.map(({ id, name }) => ({ id, name })),
              windows: windows.map(({ id, name }) => ({ id, name })),
            },
          }),
        () => fire({ t: 'event', e: 'surfacesFailed', d: {} }),
      )
    },
    select: (kind, id) => {
      if ((kind === 'display' || kind === 'window') && Number.isInteger(id)) client()?.selectSurface(kind, id as number)
    },
  }
}
