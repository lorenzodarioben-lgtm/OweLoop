# Native local journey and process-death recovery

Use a disposable local Supabase stack with email confirmations disabled. Never
pass a service-role key or hosted URL to Flutter. Android debug builds alone
permit cleartext local HTTP; release networking policy is unchanged.

## Native multi-account journey

```powershell
cd mobile
flutter test integration_test/private_beta_journey_test.dart -d emulator-5554 --dart-define=OWELOOP_TEST_SUPABASE_URL=http://10.0.2.2:55421 --dart-define=OWELOOP_TEST_ANON_KEY=<local-public-key>
```

The main account uses the real UI for group/guest/expense/back navigation.
Independent Supabase clients register the other accounts, accept invitations,
record a settlement, claim the durable guest, check exact multi-payer/non-equal
posting and reversal, filtered history, export snapshots, templates and archive/
reopen authorization. The app session is asserted unchanged by these clients.
It skips without local configuration. A skipped test is not runtime evidence.

## Real termination probe

This is a separate debug app target, never the release entry point:

```powershell
cd mobile
flutter build apk --debug -t integration_test/recovery_probe_app.dart --dart-define=OWELOOP_TEST_SUPABASE_URL=http://10.0.2.2:55421 --dart-define=OWELOOP_TEST_ANON_KEY=<local-public-key>
cd ..
node scripts/test-android-recovery.mjs emulator-5554
```

ADB must be on PATH. The host script refuses physical-device serials and checks
the emulator property. It installs the debug probe with data preserved, writes
a non-secret phase selector inside this app's private `files` directory, and
waits for sanitized checkpoints. It force-stops the actual OS process, not a
controller or widget, then starts the same installation again.

The before-send barrier occurs after the encrypted request is written but before
HTTP. The after-commit barrier occurs after real PostgREST success but before
the transport returns to the operation service. After restarting, the official
Auth session storage and Android secure storage must reload. Recovery checks
status or retries the original ID, checks persisted confirmation and asserts
exactly one unchanged expense in the disposable group. No passwords, sessions
or financial payloads are printed. The marker protocol times out rather than
retrying indefinitely. The script stops its probe app at completion and does
not remove unrelated apps or reset a shared backend.

## Secure storage that cannot be decrypted

Every store that keeps financial recovery records, unsent drafts,
deleted-account cleanup records or device preferences uses one shared
configuration, `appSecureStorage` in
`mobile/lib/core/operations/secure_storage_durability.dart`. It differs from
the plugin defaults only in `resetOnError: false`; the data file, key prefix,
ciphers and stored ciphertext are unchanged. On Android,
flutter_secure_storage 11.2.0 keeps one native storage object per namespace and
key prefix, so all of these stores share the default object. Its options are
those of the call whose initialisation first succeeds in the process; the
method runner's catch-all after initialisation uses each call's own options.
With reset on, a value that no longer decrypts is deleted and read as absent, a
`readAll` that meets one deletes every entry, and a failed initialisation
deletes the shared key. An unresolved financial request could then read as
"nothing pending". One construction anywhere with reset on would be enough, so
a source scan in `secure_storage_configuration_test.dart` of `mobile/lib/` and
`mobile/integration_test/` fails on any other `FlutterSecureStorage` or
`AndroidOptions` construction, on a constructor tear-off, and on a
`resetOnError` that is not `false`. It does not scan `mobile/test/`.

With reset off, an unreadable value fails the call and stays on disk:

- Financial operations: submit, retry, status check and Pending submissions
  stop with "No request was sent"; the screen does not show the list as empty.
- Drafts: restore fails; the draft stays until the user saves over it,
  discards it, or Clear drafts or account-deletion cleanup removes the
  account's drafts.
- Device preferences: reading the default currency fails until a new choice
  replaces it.
- Deleted-account cleanup records: reading, adding and removing fail.

The P1 probe checks this on an emulator with real Keystore ciphertext. It needs
no backend, only a local URL and a non-empty key at build time, and it is not on
the default path: `node scripts/test-android-recovery.mjs emulator-5554` and CI
run only the phases above.

```powershell
cd mobile
flutter build apk --debug -t integration_test/recovery_probe_app.dart --dart-define=OWELOOP_TEST_SUPABASE_URL=http://10.0.2.2:61421 --dart-define=OWELOOP_TEST_ANON_KEY=p1-local-probe
cd ..
node scripts/test-android-recovery.mjs emulator-5554 mobile/build/app/outputs/flutter-apk/app-debug.apk p1
```

`p1` clears the app's data, seeds a record for one account and a canary for
another, stops the app and changes one base64 character of the first record's
ciphertext. The verify phase must send nothing, fail to load rather than show
an empty list, keep the record (the host script compares it byte for byte) and
still read the canary. `p1-control` runs the same steps against an APK built
with `resetOnError: true` in `appSecureStorage`; the verify phase must fail
with a named reason and the record must be gone, which shows the probe can see
the defect.

Open risks, not yet decided:

- An unreadable cleanup record makes account deletion report failure on every
  retry, and the start-up cleanup of other recorded accounts stops with it.
- If the default object cannot initialise, every secure-storage call fails and
  the app offers no recovery.
- An unreadable financial record blocks that account's submissions on the
  device, with no way to discard it.

Covered only by the plugin model in unit tests, not natively: which store
initialises the object first, process restart and initialisation failure. Not
covered anywhere: the plugin's algorithm migration, failing writes, iOS and
physical devices.

## CI and limits

Sprint III adds `draft` / `resume-draft` after the four financial checkpoints.
The first saves exact/date/category/payer/participant configuration in the real
secure store; ADB preserves data and terminates the process. Resume checks all
fields and session reload, removes a zero-balance guest, applies the same review
logic as the form, verifies account B cannot read A's draft, and checks that
draft cleanup preserves an unresolved operation and creates zero expenses.
This debug probe exercises storage/domain actions; widget tests cover form actions.
`node --test scripts/native-checkpoint.test.mjs` deliberately withholds a marker
to prove bounded timeout and sanitized failure output.

`native-smoke.yml` runs on manual dispatch and pushes that change only the
native-test/harness paths, recovery operations/draft review source, Kotlin,
pubspec or migrations.
Ordinary presentation/source changes do not trigger
this heavier job. It uses a fresh local backend and API35 emulator on a pinned
Ubuntu runner, then stops the backend. Executed results are recorded in Sprint III;
adding this workflow does not itself establish a pass. It covers
Android emulator process termination, not physical Keystore hardware, backup/
restore, iOS, SMTP callback or hosted Edge deployment.

Executed PASS at `806fdef09e72aa41ca7616dfcae18544171dc9bc`:
[API35 native run](https://github.com/lorenzodarioben-lgtm/OweLoop/actions/runs/40118377624).
The UI/multi-account test passed and all four before/resume-before/after/
resume-after checkpoints passed. Earlier runs exposed selectors/async test setup
and the real Dart SDK absent-lookup mismatch, now covered by regressions.

The Windows host still has no configured AVD/device and its JDK21 Gradle attempt
failed at loopback initialization. No global firewall or security settings were
changed. Sprint III `43700d6` passed the schedule UI journey and all six process
checkpoints with the worker-thread native disk fence:
[API35 run](https://github.com/lorenzodarioben-lgtm/OweLoop/actions/runs/40532675974).
See [ADR 0017](decisions/0017-android-secure-storage-durability.md).
The final exact-head status/URLs belong in PR #8 and the delivery report.
