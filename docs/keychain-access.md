# API-key access

Opening Home or Models, switching providers, refreshing a model list and starting
background work must never display a Keychain password dialog. Provider badges
query metadata only. Selected-key reads are noninteractive and preserve the
difference between a missing key and a saved key that requires authorization.

On Models, **Allow access** explicitly requests access to the selected provider's
saved key. Save and removal are also explicit actions. Rejected writes stay
visible as failures; an unread blank field cannot remove a saved credential.
The app never grants itself access, broadens an item's access list, or resets the
user's Keychain. A key protected for an old ad-hoc build or a different Debug app
may need the user's approval once for the stable release identity.

## Implementation rules

- `Keychain.read` is silent by default. Only an Allow access action passes
  `allowInteraction: true`. Runtime errors propagate as access errors before any
  unauthenticated provider call; refinement still falls back to raw text.
- `Keychain.presence` requests attributes, never password data. UI code performs
  Security calls off the main actor through `CredentialEditor` or a background
  task. An inaccessible item is not represented as absent.
- Each server of one's own has its own key, which is optional (AD-469). Another scheme, host or port is
  another server; a path, the usual port written out and a name in the address are not. `OwnServerSetup`
  is the only code that decides this, for speech (`ASRConfig`) and refinement (`LLMConfig`), so nothing
  sets `baseURL` of a server in use directly: go through `changeServer` or `select`. An account reads
  `asr.custom:https:office.example:443` or `llm.custom:…`, never with a user name, a password, a path or
  a query. Without a valid address there is no server and no key field.
  Servers set up in an earlier version keep the account they had, such as `asr.custom` or `llm.lmstudio`.
  `keyRefByServer` remembers those accounts once the server changes, so the way back finds the key, and
  `SpeechServerKey.known` adds the servers that only profiles use. Nothing is moved, copied or deleted in
  the Keychain. The key of a server that nobody uses stays for the way back: choose that server again to
  remove it. Reset removes them all. `glyvox keys` also lists a key left in `asr.custom`, which every
  speech server shared before.
- A speech provider's key goes to that provider's own address alone. A server set up in an earlier
  version may still use the key saved for a provider. `SharedServerKey` names it in Models and
  `glyvox doctor`, and only the person's press changes it (AD-455).
  Models has a key field for every place in use (`SpeechServerKey`), also when only a profile has a
  server of its own, but none while a server gets a provider's key, which a key typed there would
  replace. Base URL and Model belong to the app default's server.
  `GLYVOX_RENDER_ASR=openAICompatible GLYVOX_RENDER_ASR_SERVER_KEY=groq` renders that state; with
  another `GLYVOX_RENDER_ASR` the server belongs to a profile, and `own` gives it its own key.
- The address of a server and a model ID are used when typing ends: with Return, by leaving the field or
  its page, with Reload or by quitting. Until then they stay in `Navigation.drafts`, nothing is asked of
  the server, the model field offers no list and the address says that it waits for Return (AD-467).
  Another app coming forward uses a typed model but never an unfinished address, which from then on
  needs Return, Reload or more typing: the person may be copying the rest of it. Fields for them use
  `ServerAddressRow` and `ServerTextField`. Base URL stands above its API key, so a new key never goes
  to the server before.
- Legacy lookup happens only after `errSecItemNotFound`. Passive reads never
  write. Explicit migration uses add-only semantics and re-reads the current
  item if another writer created it. Existing current values always win.
- Remove legacy first, then current. If legacy removal fails, keep current so a
  later read cannot resurrect the stale value.
- Both key editors share failure, cancellation and provider-switch behavior.
  Successful changes notify the selected model list to refresh. Late responses
  cannot replace the next provider's key or model.
- Offscreen renders use no saved credentials and do not query provider model
  APIs. `GLYVOX_RENDER_KEYCHAIN=locked` renders a synthetic recovery state.

## macOS constraint

The existing items are in the file-based login Keychain. Apple's data-protection
Keychain is a different implementation with entitlement and provisioning rules
(`keychain-access-groups` or an application identifier), its own access-group
model instead of per-item ACLs, and no view of file-based items. Moving to it
would hide every saved key until a separate migration copied it, and the copy
would need one approved read per item. Queries therefore leave
`kSecUseDataProtectionKeychain` unset.

Passive access uses two controls:

- Every non-interactive search, update and delete carries an `LAContext` with
  `interactionNotAllowed`, through `kSecUseAuthenticationContext`. This is the
  supported SecItem control. Data-protection items and authentication-UI prompts
  honor it. Add attributes carry no context.
- The file-based Keychain ignores that context, and the deprecated
  `kSecUseAuthenticationUI` values, for its ACL dialogs. Chromium documents this
  as FB16959400 and keeps `SecKeychainSetUserInteractionAllowed` with
  restoration. Glyvox scopes that process-wide switch under one lock shared by
  its credential operations, restores the previous setting even on failure, and
  fails closed if it cannot set it. It has no non-deprecated replacement for
  these items. `CredentialStore.withInteraction` is the only caller, and
  `@diagnose(DeprecatedDeclaration, as: ignored)` silences the warning on that
  function alone, so new deprecated calls elsewhere still warn. Remove the
  switch only after Apple fixes FB16959400 or after a data-protection migration.

## iPhone

iOS has only the data-protection Keychain, which shows no dialogs. Dictation stops and is
processed after the iPhone is locked, so keys there are saved with
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (AD-367): readable once the iPhone was
unlocked after starting, and never part of a backup that another device restores. A new
iPhone asks for the keys again.

Keys saved earlier have the default, readable only while unlocked. `KeyProtection` changes
them when Glyvox comes to the front, until a pass leaves none behind. It updates the one
attribute in place and never deletes, adds or reads a value, so a failed pass leaves every
key as it was. `CredentialStore.accessibility` is nil on the Mac, where nothing is added to
any query. `KeyProtectionTests` covers it with stand-ins for the Security calls.

## Checks

`python3 scripts/verify-keychain.py` creates eight disposable fixture entries with
one certificate-signed app, reads them with a rebuilt app sharing its identity,
and queries them from another identity. The successor must read them silently;
the other identity must get authorization-required errors without dialogs. The
writer also adds and updates one key without interaction, and the build must
report no deprecation warning in `Keychain.swift`.
Only the fixture entries are removed. This check runs in the local release gate.
It does not prove permission continuity on a different Mac.

## Evidence

- [Apple: macOS Keychain implementations](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
- [Apple DTS: SecItem pitfalls and best practices](https://developer.apple.com/forums/thread/724013)
- [Apple: Keychain code-signing identity](https://developer.apple.com/library/archive/technotes/tn2206/_index.html)
- [Chromium: scoped file-Keychain interaction control](https://chromium.googlesource.com/chromium/src/crypto/+/refs/heads/main/apple/scoped_keychain_user_interaction_allowed.cc)
