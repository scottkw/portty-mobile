// shortHost from the Mac repo's frontend/src/lib/sidebarPeers.ts (v2.0.1), copied alone: sidebarPeers imports
// ./remoteSession, which the viewer does not have. Its doc comment's example host name is left out.

/** First DNS label. */
export function shortHost(hostname: string): string {
  return hostname.split('.')[0]
}
