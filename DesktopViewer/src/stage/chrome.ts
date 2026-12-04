/**
 * The page side of the native chrome (CONTEXT D-12): native owns every button and sends small commands; this file
 * carries them out on the stage and answers with events.
 *
 * Sound never outlives a connection (CONTEXT D-18, RESEARCH Pitfall 8): main.ts calls mute() for every new client,
 * every connecting or reconnecting status and every new peer connection. The Mac viewer's "drop the sound and try once
 * more" path is not used, because the sound is already off before any play.
 */
import type { PageMessage } from '../bridge/bridge'
import type { ClipOutcome, ClipResult, DesktopClient } from '../upstream/desktopClient'

/** The View Only and locked toasts each show at most this often (UI-SPEC Toasts). */
export const BLOCKED_NOTICE_MS = 10_000

export type ClipOp = 'copy' | 'paste'
/** The client's outcomes as native names them; anything not listed (forbidden, busy, a bad reply) is failed. */
const CLIP_OUTCOMES: Record<ClipOp, Partial<Record<ClipOutcome, string>>> = {
  copy: { ok: 'copied', empty: 'empty', concealed: 'hidden', waiting_approval: 'approval', too_large: 'tooLarge' },
  paste: { ok: 'sent', empty: 'empty', too_large: 'tooLarge' },
}

export interface Chrome {
  unmute(): void
  /** Mutes and tells native. */
  mute(): void
  /** The hello offered sound (caps.audio). */
  setAudio(offered: boolean): void
  /** Native's mode command; anything but control is View Only. */
  setMode(mode: unknown): void
  /** The Mac's lock, from its state message: clicks and typing are off while it is locked. */
  setLocked(locked: boolean): void
  /**
   * The input layer asks before it sends anything: false in View Only or while the Mac is locked (CONTEXT D-20). With
   * `notify` (a click, scroll or key, not a pointer move) a refusal posts inputBlocked with its reason, each reason at
   * most once per 10 s.
   */
  allowInput(notify?: boolean): boolean
  /** The Show menu opened: answers surfaces or surfacesFailed (the client's own 5 s timeout). */
  surfaces(): void
  /** A pick from the Show menu; the Mac answers with a surface or selectFailed event. */
  select(kind: unknown, id: unknown): void
  /** Copy from Mac (an explicit tap only, CONTEXT D-19): answers one clip event; the text rides only in `copied`. */
  copyFromMac(): void
  /** Paste to Mac: the client chunks it within the Mac's limits. Refused in View Only (CONTEXT D-20). */
  pasteToMac(text: unknown): void
}

export function createChrome(
  doc: Document,
  video: HTMLVideoElement,
  fire: (m: PageMessage) => void,
  client: () => DesktopClient | null,
  /** DEBUG dry input: Paste to Mac never reaches the client; the probe gets `paste` and the paste reports failed. */
  dry: () => boolean = () => false,
): Chrome {
  let audio = false
  // View Only until native says Control, which it does only after a hello that grants it.
  let viewOnly = true
  let locked = false
  const blockedAt = { viewOnly: -Infinity, locked: -Infinity }
  let retry = false
  // One clipboard transfer at a time: a second command while one runs is dropped, its outcome still to come.
  let clipBusy = false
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

  const clip = (op: ClipOp, outcome: string, text?: string) =>
    fire({ t: 'event', e: 'clip', d: text === undefined ? { op, outcome } : { op, outcome, text } })

  function transfer(op: ClipOp, run: (c: DesktopClient) => Promise<ClipResult>) {
    if (clipBusy) return
    const c = client()
    if (!c) return clip(op, 'failed')
    clipBusy = true
    const done = (r: ClipResult) => {
      clipBusy = false
      // An ok copy with no text is the Mac's empty clipboard, as in the Mac viewer.
      if (op === 'copy' && r.outcome === 'ok') return r.text ? clip(op, 'copied', r.text) : clip(op, 'empty')
      clip(op, CLIP_OUTCOMES[op][r.outcome] ?? 'failed')
    }
    run(c).then(done, () => done({ outcome: 'failed' }))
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
    unmute,
    mute,
    setAudio: (offered) => {
      audio = offered
    },
    setMode: (mode) => {
      viewOnly = mode !== 'control'
    },
    setLocked: (on) => {
      // Each new lock says so on its first blocked tap, as the Mac viewer does (once per lock, then every 10 s).
      if (on && !locked) blockedAt.locked = -Infinity
      locked = on
    },
    allowInput: (notify = true) => {
      const reason = viewOnly ? 'viewOnly' : locked ? 'locked' : null
      if (reason === null) return true
      if (notify && Date.now() - blockedAt[reason] >= BLOCKED_NOTICE_MS) {
        blockedAt[reason] = Date.now()
        fire({ t: 'event', e: 'inputBlocked', d: { reason } })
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
    copyFromMac: () => transfer('copy', (c) => c.copyFromMac()),
    pasteToMac: (text) => {
      if (viewOnly || typeof text !== 'string') return clip('paste', 'failed')
      if (dry()) {
        fire({ t: 'event', e: 'inputProbe', d: { s: 'paste' } })
        return clip('paste', 'failed')
      }
      transfer('paste', (c) => c.pasteToMac(text))
    },
  }
}
