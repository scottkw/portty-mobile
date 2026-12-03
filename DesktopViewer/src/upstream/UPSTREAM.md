# Upstream fork record

Source: the Portty Mac repo, `frontend/src/lib/`, tag **v2.0.1**, commit **99cd187b129430d22809badb5da63437d830fcb4**.
The Mac repo HEAD at fork time was `2928414867cc3fccb1b2198df9346f86256034bb`; `git diff v2.0.1 29284148` over
these files is empty, so the desktop sources are identical at both commits.

Copied with `git -C ~/dev/portty show v2.0.1:frontend/src/lib/<file>` (and `v2.0.1:LICENSE`).

| File | sha256 as copied | State |
|------|------------------|-------|
| desktopClient.ts | 51d48f401e0a2ebbf2a1a9effab7e887a15b272cb9569cc25937bd76f52c7420 | edited (local changes below) |
| desktopInput.ts | 0a57ff028afece1fc30396d16843b6c67fff1ed8eebe8839feb5dfb1807587ce | byte-identical |
| webMode.ts | f3785b754a291a46398297d62c7cca4a00912efae9c6f85766a2011103c0bce2 | byte-identical |
| pasteGuard.ts | 5e29363f9e58bfd6cc532486eb01b159ff67bd0d5d3dd13efa99e1a871336134 | byte-identical |
| peerDesktop.ts | 808db56ed08828927ffa324848fe475fe0eb202c4249b6b941356ded61408cb0 | edited (one import, local change 3) |
| shortHost.ts (from sidebarPeers.ts) | 6d6dd6e223b3a97ab791399dd399e61019234740528dc876877a403704ea1516 (whole sidebarPeers.ts) | one function copied (local change 4) |
| LICENSE (repo root) | 7ced74827c6bc5a118073ce6c38bfe290f936fa588e8e97bb87aaea568c03660 | byte-identical |

Not forked: `pinchZoom.ts` (it is the terminal font-size pinch, not desktop zoom; RESEARCH Finding 1).

`../components/DesktopView.ts` holds only the `VideoRect` type from the Mac's `components/DesktopView.tsx`, so
the fork's `import type { VideoRect } from '../components/DesktopView'` resolves without editing the fork.

## Local changes

Changes 1 and 2 are in `desktopClient.ts`, 3 in `peerDesktop.ts`, 4 is the new `shortHost.ts`; nothing else in the fork
changes.

1. **Defaults that throw.** In `createDesktopClient`, the default `transport` (a `webSocketTransport` to
   `wss://<page host>/desktop/ws`) and the default `check` (`fetchCheck` / `fetchGuestCheck`) are replaced by
   `mustInject('transport')` and `mustInject('check')`, a small helper added just above `createDesktopClient` that
   returns a function throwing `desktop client: <name> must be injected`. No page code path can open a WebSocket or
   fetch on its own; native supplies both through the bridge.
2. **Check routes deleted.** `fetchGuestCheck` and `fetchCheck` (the file's last two functions) are deleted, so the
   page holds no request to the Mac's check routes (CONTEXT D-05 as reconciled: native maps the refused handshake
   status to a verdict; the guest check goes through native too, D-08).
3. **peerDesktop.ts: one import.** `import { shortHost } from './sidebarPeers'` becomes `from './shortHost'`. The
   rest of the file is byte-identical. The page uses only `watchLocalNetwork`, `LOCAL_NETWORK_MS` and `realClock`;
   `createPeerDesktopOptions` (which would open `webSocketTransport`) is unused and tree-shaken out.
4. **shortHost.ts.** `shortHost` copied alone from `sidebarPeers.ts`, because `sidebarPeers.ts` imports
   `./remoteSession`, which the viewer does not have. Its doc comment's example host name is left out.

`webSocketTransport`, `defaultDesktopWsUrl` and `defaultGuestWsUrl` stay in the source, unused; the build
tree-shakes them out (`scripts/viewer-bundle.sh check` rejects `new WebSocket` in the bundle).

## Ported tests

The Mac's own suites from `frontend/src/lib/__tests__/` at v2.0.1, copied into `__tests__/` with
`git -C ~/dev/portty show v2.0.1:frontend/src/lib/__tests__/<file>`. No forked source was changed to make them pass.

| File | sha256 as copied | Local changes |
|------|------------------|---------------|
| desktopClient.test.ts | dc7a3850e852db7317616383a015f99b5863ef533806e3deacba40664c816ace | T1, T2 |
| desktopClient.guest.test.ts | 821f6e17634e9d96ecb5e47677da6c109c8009650a8df2c2296b1de7b9e8c7e8 | T1, T2, T3, T4 |
| desktopInput.test.ts | 5e926f153a8ab380e34742acfdce1ba2acf7691b43d364528c3aa01fb69c3b8e | T1 |
| pasteGuard.test.ts | 03cec385e021621797977c144a385dea9926cf21c43dbc7f851d077a59602335 | T5 |
| peerDesktop.test.ts | 28c355080dcc8960825f8cd102ecb20dd878265a2c6229d59ea9cd5d194ef2cd | T4 |

- **T1. Fixture paths.** Each fixture read from the Mac repo's `internal/desktop/testdata/` now reads
  `'../../../../PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1/<file>'` (same `resolve(__dirname, ...)` call). The vendored
  `input-v1.jsonl`, `signal-v1.jsonl` and `signal-guest-v1.jsonl` are byte-identical to the Mac's v2.0.1 testdata.
  Comments that name the Mac's fixture folder stay as they were.
- **T2. Tests of the deleted check functions removed** (local change 2): the `fetchCheck` describe (8 tests) and its
  import in `desktopClient.test.ts`; the `fetchGuestCheck` `it.each` (6 tests) and its import in
  `desktopClient.guest.test.ts`.
- **T3. The default-transport test asserts the fork's default** (local change 1). "opens the guest socket by default on
  a guest page and the own-account socket elsewhere" becomes "opens no socket by default on a guest page or elsewhere:
  the transport must be injected": the same loop with the same `WebSocket` stub now expects no socket at all.
- **T4. Example host names.** Two made-up tailnet names (the guest test's unused `location.host`, and the
  `desktopTabLabel` host, where only the first label counts) become `mac.example.invalid` and
  `office-air.example.invalid`, so the repo holds no tailnet names.
- **T5. pasteGuard without xterm.** The suite imported `@xterm/xterm` and `../../components/TerminalPanel.tsx?raw`;
  the viewer has neither, and adding xterm would be a new dependency. A bare textarea stands in for xterm's helper
  textarea in the two guard tests (the bug, and the guard leaving the textarea empty, minus the check that xterm still
  sends the paste once). "keeps bracketed paste" (xterm behaviour) and the TerminalPanel wiring test are left out.
