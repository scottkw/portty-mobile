# App Store Connect answers (drafts)

Recommended answers for the App Store Connect forms. Nothing here is entered or submitted without the user's explicit approval at that moment (CONTEXT D-14). Items marked with a pending token are decided in a later plan; `scripts/check-metadata.sh --final` fails until they are filled.

## Age rating

Answer **None** or **No** to every questionnaire item: no violence, sexual content, profanity, horror, drugs, alcohol, tobacco, gambling, contests, medical information, user-generated content, messaging or chat, advertising, or in-app purchases.

- **Unrestricted Web Access: No.** The app's web view loads only the desktop viewer page bundled inside the app; it has no address bar and opens no websites (RESEARCH Assumption A11). The user confirms this reading when entering the form.
- Expected result: the lowest age rating Apple offers.

## Content rights

**No**, the app does not contain, show or access third-party content. Everything it shows comes from the user's own Mac, or from the built-in Demo Mode samples written for this app.

## App Privacy

**Data Not Collected** ("No, we do not collect data from this app").

- Basis: `.planning/phases/07-app-store-release/07-PRIVACY-AUDIT.md` (plan 07-01), which audits every network call site. There is no analytics, crash-reporting or advertising code; the only third-party library is SwiftTerm, which has no network use. Connections go only to the user's own Mac and, at the user's direction, to Tailscale's API.
- **Assumption A6, for the user to confirm:** Tailscale is the user's own service, chosen and configured by the user, and is not a "third-party partner" of ours under Apple's definition. The Tailscale credential is sent only on the user's own device-list request and is not kept by us. If the user reads this differently, the label must change before release.
- Apple's own opt-in crash and usage sharing belongs to Apple and does not change this label.

## Export compliance

Recommended answers (RESEARCH "Compliance items CONTEXT does not list"; CONTEXT D-07):

- `ITSAppUsesNonExemptEncryption = NO` is already set in the app's build settings, so App Store Connect does not ask per build.
- If asked: the app uses **encryption limited to that within the Apple operating system** (TLS through URLSession and WebKit; WebRTC DTLS-SRTP inside WebKit's own stack). The app implements no encryption of its own and links no WebRTC or crypto library (only system frameworks and the Swift runtime).
- **No documentation upload** is required for this category.
- The annual self-classification report question is the user's legal call (RESEARCH OI-6); it is not answered here.
- This answer stops being true if a native WebRTC or crypto library is ever added.

Confirmed by the user on 2026-12-07: **exempt-os-no-report**. Encryption is limited to that within the Apple operating system, no documentation upload, and no year-end self-classification report (the user's reading). `ITSAppUsesNonExemptEncryption = NO` stays in the build.

## EU Digital Services Act trader status

Apple asks every developer to declare trader status, even without EU distribution. This is a legal self-assessment by the user: a trader must publish an address, phone number and email on the product page; a non-trader declares "This is not a trader account". No contact detail is written in this repo.

Status: not a trader (declared by the user in App Store Connect, 2026-12-07).

## Pricing and availability

- Price: **Free** (Tier 0). No in-app purchases, no subscriptions.
- Availability: 174 countries or regions (all except China mainland), Public distribution (entered 2026-12-08; China mainland dropped by the user: AIGC declaration and security assessment required there, and the app depends on Tailscale).
- Not offered on Apple Silicon Macs or Apple Vision Pro (user decision 2026-12-08: untested there, and Mac users have the Portty Mac app).
- Version release: **manual release** after approval; the user presses Release (CONTEXT D-15).
