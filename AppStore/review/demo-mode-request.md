Not sent (user decision, 2026-12-05): kept as a fallback reply if App Review asks about Demo Mode.

# Demo Mode prior-approval request

The user sends this from their own App Store Connect account (Contact Us for App Review; if no topic fits a question before submission, a Meet with Apple App Review appointment with this text as the question). The executor never sends it (CONTEXT D-09, D-14). Fill the bracketed line before sending; do not commit the filled-in copy. The 05-14 draft did not exist when this was written, so this text follows CONTEXT D-09.

Apple documents no channel that grants approval in advance (RESEARCH OI-1); the request having been made, with its date and channel recorded in 07-RELEASE-LOG.md and the review notes, is what Phase 7 criterion 2 counts.

---

Subject: Demo Mode for review of Portty Mobile, a client for the user's own Mac

App: Portty Mobile
Apple ID: [the app's Apple ID from App Store Connect > App Information]

Hello App Review,

Portty Mobile is a free iPhone and iPad app that opens the terminal sessions and the desktop of the user's own Mac. It works only with a Mac running Portty, a free, open-source Mac app (https://portty.app), and it reaches that Mac over the user's own Tailscale network, which the user sets up with the Tailscale app.

A reviewer has no Mac running Portty and no Tailscale network with such a Mac on it, so the app as shipped has nothing to connect to during review. The app also has no accounts of its own, so there is no demo account we could provide. We are not withholding an account for legal or security reasons; there is simply no account, and the thing the app connects to is the user's own computer.

So the app includes a built-in Demo Mode. "Try Demo Mode" is on the first screen (and in Settings > Help). It shows every primary surface with scripted data on the device: the list of Macs, the shared terminal sessions, a working terminal with its key bar, and a remote desktop with its controls. Demo Mode needs no network and sends nothing anywhere. "Exit Demo" returns to the first screen. The review notes will give the same steps.

Guideline 2.1(a) mentions a built-in demo mode in place of a demo account with prior approval. Could you confirm that reviewing Portty Mobile through Demo Mode is acceptable? If you would prefer something else, such as a video of the app running on a physical iPhone with a real Mac, we will provide it.

Thank you.
