# 0020: WebP and PDF receipts

- Status: Accepted
- Date: 2026-12-03

Amends [0016](0016-private-receipt-gateway.md). Everything in 0016 still applies
unless this record changes it.

## Context

0016 accepted only PNG and JPEG and named PDF/WebP as deliberately unsupported.
The roadmap's "Receipt extensions" item asks for both while preserving private
access, bounded content, same-ID retry and ready-file retention. Many receipts
arrive as PDF documents, and Android cameras and browsers increasingly save WebP.
Flutter decodes WebP in its image codecs, so WebP needs no viewer. Rendering PDF
in the app would need a new rendering dependency.

## Decision

- **Accepted types:** `image/png`, `image/jpeg`, `image/webp` and
  `application/pdf`, each up to 4 MiB. Images keep the 4096-pixel side limit.
  Migration `20261203010000_receipt_pdf_webp.sql` widens the
  `expense_receipts.mime_type` check, the `reserve_expense_receipt` allow-list
  (opaque keys end `.webp` or `.pdf`) and the private bucket's
  `allowed_mime_types`. A missing bucket is created with the new configuration.
  An existing bucket is widened only from the exact private, 4 MiB, PNG/JPEG
  configuration 0016 created. An already-widened private bucket with a limit of
  4 MiB or less is accepted only if its MIME array is exactly `image/png`,
  `image/jpeg`, `image/webp`, `application/pdf`, in that order. Any public,
  unbounded or over-4 MiB bucket, or any other MIME array, stops the migration.
- **Gateway sniffing.** The declared type must equal the sniffed type, as before.
  WebP: `RIFF` size equal to the file length, the `WEBP` fourcc, a first chunk of
  `VP8 `, `VP8L` or `VP8X`, every chunk inside the file, exactly one image
  bitstream with a valid key-frame start code or lossless signature, and
  dimensions within 4096. Animated WebP, including an `ANIM` or `ANMF` chunk
  without the animation flag, is rejected. PDF: a `%PDF-1.x` or `%PDF-2.x` header
  and a final `startxref <offset> %%EOF` trailer within the last 1024 bytes, where
  the offset is inside the file, so a truncated upload fails. Only space, tab, CR
  and LF may follow `%%EOF`; trailing NUL or 0x1A padding is rejected.
- **No PDF content scan.** The gateway checks PDF structure only and never looks
  for active content. Compressed streams are effectively random bytes, so a
  scan for names such as `/JS` matched by chance (on 400 random streams each,
  about 4% of 1 MiB and 16% of 4 MiB streams) while proving nothing about the
  decompressed content.
  The external viewer the user chooses is the safety boundary for PDFs.
- **Rejection versus unknown outcome.** Only a validation failure the gateway
  finds before reserving an intent or writing an object returns HTTP 400 with
  `"code": "receipt_rejected"`. The client reports "This file can't be attached"
  for that marker alone. Every other non-success response, a 400 without the
  marker, or a timeout remains an unknown outcome that keeps the selected bytes
  and ID for explicit same-ID retry (0010, 0016). A rejected retry keeps the
  selection and says an earlier attempt may have been stored.
- **Client.** The picker offers `png`, `jpg`, `jpeg`, `webp` and `pdf` (Android
  MIME types; iOS `org.webmproject.webp` and `com.adobe.pdf`). Selection checks
  the extension against leading bytes (`RIFF`...`WEBP`, `%PDF-`). WebP previews
  in the app exactly like PNG/JPEG.
- **PDF opens externally.** After an explicit tap, the app downloads the PDF
  through the same authenticated private Storage read, writes it with an opaque
  name through `ExportSharing.shareFile` into the account-private temporary folder
  that exports use, and hands it to the system share sheet (`share_plus`, already
  a dependency). The account, and whether the receipt section is still current
  (same page and session), are checked at entry, before the write and again before
  the share sheet. A dismissed or failed handoff starts cleanup of its file at
  once (see the plugin copy below for when that cleanup keeps the file). A
  completed or unreported one is kept so the destination can read it. After 24
  hours it is eligible for deletion, which OweLoop attempts when that account
  shares again, so a file stays longer if no share happens or its deletion
  fails. Export cleanup (account deletion, "clear temporary export files")
  attempts it at any age. On Android the plugin
  copy below can go sooner. No PDF is rendered in OweLoop.
- **Android plugin copy.** On Android, `share_plus` 13.3.1 copies every shared
  file, under the same name, into `share_plus/` inside the app's cache directory
  (the same directory `getTemporaryDirectory()` returns) and empties that folder
  when the next share starts, whichever account starts it. That folder is shared
  by all accounts on the device, so OweLoop's own cleanup there is
  account-scoped and name-matched: it deletes a copy only together with the file
  of the same name it deletes from the sharing account's folder, that is the
  handoff's own file on dismissal or failure, and each file export cleanup or
  the 24-hour prune removes. It deletes the copy before that file. A copy that
  is already gone, for example because the plugin emptied its folder, counts as
  cleaned up and the file is deleted. When the copy cannot be deleted, the file
  is kept so the 24-hour prune or export cleanup can still find the copy by name
  later. Export cleanup attempts every file, then reports one error even if several
  failed. A dismissed handoff reports the deletion error of its own file. The
  prune is best effort: it attempts every eligible file, then the share continues
  and the error is not shown. A failed handoff reports its original share error
  instead. If a listed file is gone before the prune reads its age, its copy is
  still deleted by that name. This qualifies
  [0013](0013-templates-and-export-snapshots.md)'s "Cancelled/error
  files are deleted": a cancelled or failed handoff's file stays until a later
  cleanup when it or its plugin copy cannot be deleted. It never follows
  links, deletes directories or touches any other file, so one account's cleanup
  leaves another account's copies in place. The shared filename carries no
  account identifier. iOS makes no such copy, and the cleanup does nothing when
  the folder is absent. CSV and JSON data exports use the same path and get the
  same cleanup.
- **One share at a time.** On Android a second handoff empties `share_plus/`
  while the first destination may still be reading, and takes over the first
  one's result callback. `ExportSharing` therefore refuses a share while another
  is being prepared or is open, whichever account or screen starts it, and says
  so. A refused share is not queued. The system can lose a result, so an open
  share stops blocking others two minutes after its handoff. The CSV page or the
  receipts section that started it stays busy while no result arrives; reopening
  it clears that. It has no time limit of its own, because one that ended the
  wait would discard the real result of a share that is only slow. The guard ends
  when the result arrives, so a destination that is still reading after that can
  lose the plugin's copy to the next share.
- **Unchanged:** digest-bound intents, service-only completion and cleanup,
  restrictive Storage policies, no public or signed URLs, same-ID retry in memory,
  and a lost completion response never deletes a possibly ready object.

## Alternatives considered

- **In-app PDF rendering** needs a new native dependency and puts a document
  parser inside the app. Rejected for this slice.
- **A signed URL opened in a browser** would create a bearer link to private
  content, which 0016 forbids.
- **Rasterising PDFs on the server** needs a new trusted service with a document
  parser. Out of scope.

## Consequences

- A shared PDF leaves OweLoop's control once another app receives it; the
  destination controls its own copy. The notice says so.
- Structural sniffing does not prove a PDF is harmless. No content scan is done;
  the external viewer the user chooses is responsible for rendering it safely.

## Follow-up actions

- Profile the Android and iOS pickers and share sheets with real WebP and PDF
  files before distribution; widget tests use fakes for both.
- **Durable selected bytes stay out of scope.** Keeping a picked file across
  process death would need an encrypted, account-scoped byte store outside the
  financial-operation store (4 MiB per file exceeds what the secure-storage
  record design holds comfortably), a size and age bound, cleanup on account
  change and deletion, and a rule that a restored selection only re-offers the
  same receipt ID for explicit retry. It needs its own decision.
- Privacy and retention notices for receipt files remain a release gate (0016).
