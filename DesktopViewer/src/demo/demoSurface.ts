/**
 * Demo Mode's sample desktop (CONTEXT D-09, UI-SPEC "Demo canvas palette"): everything is drawn here on a 2D canvas,
 * with no image or video asset and no real Mac imagery. Pure drawing: the scene and the time come in as arguments.
 */

/** One display's logical size; the canvas, and so the stream, is exactly this many pixels. */
export const DEMO_W = 1440
export const DEMO_H = 900

export const DEMO_TITLE = 'Sample window'
export const DEMO_BODY =
  'This is a sample desktop drawn by Portty. Drag to move the pointer and tap to click. Pinch to zoom. Show the keyboard to type here.'

/** The demo shows at most this many typed characters (the newest). */
export const DEMO_TEXT_MAX = 200

export interface DemoScene {
  /** 1 or 2: Display 2 has its own wallpaper, so a switch is visible. */
  display: number
  /** The Sample window shared on its own: it fills the frame. */
  windowOnly: boolean
  /** The pointer, normalised 0 to 1 over the frame. */
  pointer: { x: number; y: number }
  clicks: number
  text: string
  locked: boolean
  now: Date
}

const WALLPAPER: Record<number, [string, string]> = { 1: ['#2B3A55', '#141B2B'], 2: ['#3A2B55', '#1B142B'] }
const MENU_BAR = 28
const TITLE_BAR = 36
const FONT = 'system-ui, sans-serif'

const pad = (n: number) => String(n).padStart(2, '0')
export const clockText = (d: Date, seconds = true) =>
  `${pad(d.getHours())}:${pad(d.getMinutes())}${seconds ? `:${pad(d.getSeconds())}` : ''}`

/** Words wrapped to `width`; a newline always breaks. */
function wrap(ctx: CanvasRenderingContext2D, text: string, width: number): string[] {
  const lines: string[] = []
  for (const para of text.split('\n')) {
    let line = ''
    for (const word of para.split(' ')) {
      const next = line === '' ? word : `${line} ${word}`
      if (line !== '' && ctx.measureText(next).width > width) {
        lines.push(line)
        line = word
      } else {
        line = next
      }
    }
    lines.push(line)
  }
  return lines
}

function wallpaper(ctx: CanvasRenderingContext2D, display: number) {
  const [top, bottom] = WALLPAPER[display] ?? WALLPAPER[1]
  const g = ctx.createLinearGradient(0, 0, 0, DEMO_H)
  g.addColorStop(0, top)
  g.addColorStop(1, bottom)
  ctx.fillStyle = g
  ctx.fillRect(0, 0, DEMO_W, DEMO_H)
}

function sampleWindow(ctx: CanvasRenderingContext2D, s: DemoScene, x: number, y: number, w: number, h: number) {
  const r = s.windowOnly ? 0 : 12
  ctx.save()
  ctx.shadowColor = 'rgba(0,0,0,0.3)'
  ctx.shadowBlur = s.windowOnly ? 0 : 24
  ctx.fillStyle = '#F2F2F7'
  ctx.beginPath()
  ctx.roundRect(x, y, w, h, r)
  ctx.fill()
  ctx.restore()
  ctx.save()
  ctx.beginPath()
  ctx.roundRect(x, y, w, h, r)
  ctx.clip()
  ctx.fillStyle = '#E5E5EA'
  ctx.fillRect(x, y, w, TITLE_BAR)
  ctx.restore()
  ctx.strokeStyle = '#C7C7CC'
  ctx.lineWidth = 1
  ctx.beginPath()
  ctx.roundRect(x + 0.5, y + 0.5, w - 1, h - 1, r)
  ctx.stroke()

  ctx.fillStyle = '#1C1C1E'
  ctx.textAlign = 'center'
  ctx.textBaseline = 'middle'
  ctx.font = `600 16px ${FONT}`
  ctx.fillText(DEMO_TITLE, x + w / 2, y + TITLE_BAR / 2)

  const inner = w - 64
  ctx.textAlign = 'left'
  ctx.textBaseline = 'top'
  ctx.font = `20px ${FONT}`
  let ty = y + TITLE_BAR + 28
  for (const line of wrap(ctx, DEMO_BODY, inner)) {
    ctx.fillText(line, x + 32, ty)
    ty += 28
  }
  ctx.font = `600 18px ${FONT}`
  ctx.fillText(`Clicks: ${s.clicks}`, x + 32, ty + 12)

  // The text box: only what was typed, newest lines kept.
  const bx = x + 32
  const by = ty + 52
  const bh = y + h - 32 - by
  ctx.fillStyle = '#FFFFFF'
  ctx.strokeStyle = '#C7C7CC'
  ctx.beginPath()
  ctx.roundRect(bx, by, inner, bh, 8)
  ctx.fill()
  ctx.stroke()
  ctx.fillStyle = '#1C1C1E'
  ctx.font = `18px ui-monospace, Menlo, monospace`
  const lines = wrap(ctx, s.text, inner - 24)
  const fit = Math.max(1, Math.floor((bh - 20) / 24))
  lines.slice(-fit).forEach((line, i) => ctx.fillText(line, bx + 12, by + 10 + i * 24))
}

function menuBar(ctx: CanvasRenderingContext2D, now: Date) {
  ctx.fillStyle = 'rgba(0,0,0,0.4)'
  ctx.fillRect(0, 0, DEMO_W, MENU_BAR)
  ctx.fillStyle = '#FFFFFF'
  ctx.font = `14px ${FONT}`
  ctx.textAlign = 'right'
  ctx.textBaseline = 'middle'
  ctx.fillText(clockText(now), DEMO_W - 16, MENU_BAR / 2)
}

function lockScreen(ctx: CanvasRenderingContext2D, now: Date) {
  ctx.fillStyle = 'rgba(0,0,0,0.5)'
  ctx.fillRect(0, 0, DEMO_W, DEMO_H)
  ctx.fillStyle = '#FFFFFF'
  ctx.strokeStyle = '#FFFFFF'
  ctx.textAlign = 'center'
  ctx.textBaseline = 'middle'
  ctx.font = `200 120px ${FONT}`
  ctx.fillText(clockText(now, false), DEMO_W / 2, DEMO_H / 2 - 40)
  // A padlock: the shackle, then the body.
  const cx = DEMO_W / 2
  const top = DEMO_H / 2 + 80
  ctx.lineWidth = 6
  ctx.beginPath()
  ctx.arc(cx, top + 20, 16, Math.PI, 0)
  ctx.stroke()
  ctx.beginPath()
  ctx.roundRect(cx - 26, top + 20, 52, 40, 6)
  ctx.fill()
}

function pointer(ctx: CanvasRenderingContext2D, x: number, y: number) {
  const p: [number, number][] = [
    [0, 0],
    [0, 22],
    [6, 17],
    [10, 26],
    [14, 24],
    [10, 15],
    [17, 15],
  ]
  ctx.beginPath()
  p.forEach(([dx, dy], i) => (i === 0 ? ctx.moveTo(x + dx, y + dy) : ctx.lineTo(x + dx, y + dy)))
  ctx.closePath()
  ctx.fillStyle = '#FFFFFF'
  ctx.fill()
  ctx.strokeStyle = '#000000'
  ctx.lineWidth = 1
  ctx.stroke()
}

/** Draws one frame of the scene. */
export function drawDemo(ctx: CanvasRenderingContext2D, s: DemoScene): void {
  if (s.windowOnly) {
    ctx.fillStyle = '#000000'
    ctx.fillRect(0, 0, DEMO_W, DEMO_H)
    sampleWindow(ctx, s, 0, 0, DEMO_W, DEMO_H)
  } else {
    wallpaper(ctx, s.display)
    menuBar(ctx, s.now)
    sampleWindow(ctx, s, 240, 140, 960, 600)
  }
  if (s.locked) lockScreen(ctx, s.now)
  else pointer(ctx, s.pointer.x * DEMO_W, s.pointer.y * DEMO_H)
}
