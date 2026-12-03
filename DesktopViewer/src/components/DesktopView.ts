// The VideoRect type and videoContentRect from the Mac's DesktopView.tsx (v2.0.1), copied unchanged, so the fork's
// `import type { VideoRect } from '../components/DesktopView'` resolves unedited and the letterbox math stays upstream's.
export interface VideoRect {
  x: number
  y: number
  width: number
  height: number
}

/**
 * Where the video content sits inside the element under object-fit: contain, so a click on the black letterbox is not
 * a click on the desktop. Zero when either size is unknown.
 */
export function videoContentRect(
  elementWidth: number,
  elementHeight: number,
  videoWidth: number,
  videoHeight: number,
): VideoRect {
  if (elementWidth <= 0 || elementHeight <= 0 || videoWidth <= 0 || videoHeight <= 0) {
    return { x: 0, y: 0, width: 0, height: 0 }
  }
  const scale = Math.min(elementWidth / videoWidth, elementHeight / videoHeight)
  const width = videoWidth * scale
  const height = videoHeight * scale
  return { x: (elementWidth - width) / 2, y: (elementHeight - height) / 2, width, height }
}
