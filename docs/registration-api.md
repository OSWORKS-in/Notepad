# OSNotepad: Registration service API (v1)

**OSWORKS** · For OSWORKS developers · Version 0.4.0, 21 Dec 2026

The contract between OSNotepad (`Notepad.Registration.Client`) and the OSWORKS registration service. It covers parts B
and C of the change request of 19 Dec 2026 and the service requirements SV-01 to SV-08.

- **Base URL:** the service's `https://` address. OSNotepad reads it from `NOTEPAD_REGISTRATION_URL`: in `.env` on a
  developer's computer (see `.env.example`), and as the repository variable of that name on GitHub (see
  [releasing.md](releasing.md)). Every build puts it into the installed app. Set in
  the shell, the same variable points a development run at a local service.
- **Transport:** HTTPS. Bodies are JSON both ways (`Content-Type: application/json`).
- **Timeouts and retries:** OSNotepad waits 5 s to connect and 10 s for an answer, and up to 2 minutes for the answer to
  a key email, because the service sends that email before it answers. Only the key email is retried by itself (see
  `/registrations/key`); for everything else an Admin presses the button again.
- **When OSNotepad calls:** only for the calls below, and only when an Admin acts or a recovery key is waiting to be
  emailed (every 5 minutes while OSNotepad is open, at start and at an Admin's sign-in). Nothing else in OSNotepad uses the
  network (NFR-02, NFR-10, RT-17).

## Identifiers

| Name | What it is |
| --- | --- |
| `install_id` | A random UUID that OSNotepad makes once per installation (stored in its `settings` table). It identifies the copy of OSNotepad, not the computer or a person. |
| `app` | `"notepad"`. The service keeps registrations per app, so one service can serve more OSWORKS apps later. `install_id` is unique per `app`. |
| `token` | 32 random bytes (URL-safe base64), issued once when the first code is verified. OSNotepad keeps it; the service keeps only its SHA-256 (SV-03). Sent as `Authorization: Bearer <token>`. |

## Calls

### `POST /api/v1/registrations`: start, or send a new code

```json
{
  "install_id": "4b0f…",
  "app": "notepad",
  "app_version": "0.4.0",
  "email": "owner@example.com",
  "business_name": "Ravi Stores",
  "consent_at": "2026-12-21T05:10:00Z"
}
```

`business_name` may be `null`. **202** `{"status": "code_sent"}`: a 6-digit code was emailed to `email`.

Calling it again while the install is not yet verified replaces the details and the code. **Send a new code** in
OSNotepad does exactly that. For an install that is already verified it answers **409** `already_registered`.

### `POST /api/v1/registrations/verify`: check a code

```json
{ "install_id": "4b0f…", "code": "123456" }
```

`app` may be added; when it is left out the service reads `"notepad"`. OSNotepad leaves it out.

- **Without** a token, for the first registration: **200** `{"token": "…"}`. The registration is now verified, and
  the service emails a short thank-you ("Thanks for registering OSNotepad"). That email is a best effort: if it fails,
  the registration still stands.
- **With** the bearer token, for an email change: **200** `{"status": "email_changed"}`. The new address replaces
  the old one.

A code lasts **10 minutes** and allows **5 wrong tries** (CR-B3). After that it is deleted, and the answer is
`code_expired`.

### `POST /api/v1/registrations/key`: email a recovery key (bearer)

```json
{ "key": "RK7Q-M2XD-94PL-TWEN-8HJC" }
```

**202**: the key was handed to the mail provider. The service sends the email **synchronously**: no job queue and no
database row, and it never logs the key (SV-02). OSNotepad sends a new key after the first verification, after each
email change, after each recovery, and when the registered Admin asks for one (**Account → Registration → Send a
new recovery key**, for a key email that never came or was lost).

If this call fails, OSNotepad holds the key on the computer (the "outbox") and shows it once on screen. It calls
again by itself every 5 minutes while OSNotepad is open, at each start, and at each Admin sign-in, so no one has to sign
in for the email to go out. While no key is held, these tries only look in OSNotepad's own database and call nothing.
It deletes the held key as soon as the answer is 202 (CR-C4), or
`bad_token` / `not_found` (the registration is gone, so the email can never be sent).

**One key, one email.** OSNotepad never runs two of these calls at the same time. Its screen waits 10 s at most; after that
it shows the key once, and the same call goes on in the background. When a call ends without an answer, OSNotepad cannot
know whether the email went out, so it sends **the same key again** later. The service must expect this:

- A key it has already emailed to the registered address is answered **202**, without a second email.
- While the first email is still being sent, the answer is **429** `rate_limited`, and OSNotepad tries later.
- When the email fails, the same key can be sent again at once.

The service keeps only a SHA-256 of the key for this, in memory, for 24 hours; a restart forgets it (SV-02). A
service without this change (made on 25 December 2026) emails such a key twice.

### `POST /api/v1/registrations/email`: change the email (bearer)

```json
{ "email": "new@example.com" }
```

**202**: a code was emailed to the new address. It is confirmed with `/verify` plus the token. Calling it again
sends a new code.

### `DELETE /api/v1/registrations`: unregister (bearer)

**204**: the registration and its codes are deleted (SV-06). When support has deleted it first, the token no longer
matches anything and the answer is `401 bad_token`; OSNotepad treats that, and `404 not_found`, as already done.

## Errors

Every failure has a JSON body `{"error": "<code>"}`.

| Status | `error` | When | OSNotepad says |
| --- | --- | --- | --- |
| 401 | `bad_token` | Missing or wrong bearer token | "OSWORKS did not recognise this computer. Contact OSWORKS support." |
| 404 | `not_found` | No such registration, or no code waiting | "There is nothing to confirm. Start again." |
| 409 | `already_registered` | `POST /registrations` for a verified install | "This computer is already registered." |
| 410 | `code_expired` | Code older than 10 minutes, or 5 wrong tries | "This code has expired. Send a new code." |
| 422 | `wrong_code` | Wrong code; also `"tries_left": n` | "That code is not right. n tries left." |
| 422 | `invalid` | A field is missing or malformed; also `"fields": [...]` naming them | "OSWORKS could not accept these details. Check the email address." |
| 429 | `rate_limited` | Too many calls; `Retry-After: <seconds>` header | "Too many tries. Try again in n minutes." |
| 502 | `mail_failed` | The mail provider refused the email; nothing was saved | "The registration service is not answering. Try again later." |
| 5xx | any | Service fault, or an unknown code | "The registration service is not answering. Try again later." |

A connection that cannot be made, or a timeout, is **offline** to OSNotepad: "No internet connection. Try again
later." (CR-B7). Nothing changes on the computer.

**Rate limits (SV-05):** per install, 10 calls an hour; per email address, 5 codes an hour; per IP address, 30 calls
an hour.

## What is stored

| Where | What |
| --- | --- |
| Service: `registrations` | `install_id`, `app`, `app_version`, `email`, `business_name`, `consent_at`, `registered_at`, `last_contact_at`, `token_hash`, `verified_at` (SV-01) |
| Service: `verification_codes` | `code_hash`, `purpose` (`register` or `change_email`), `new_email`, `expires_at`, `wrong_tries`; deleted when used or cancelled, and within 5 minutes of expiring. Registrations never verified are deleted after a day |
| OSNotepad: `registration` | `status`, `email`, `pending_email`, `business_name`, `consent_at`, `token`, `key_hash` (SHA-256), `registered_at`, the registering Admin, and `outbox_key` **only** while a key email is owed |

The recovery key itself is stored nowhere except, for that short window, in OSNotepad's outbox (RT-08).

## The recovery key

- 20 characters of Crockford base32, which is 100 random bits, shown as `XXXX-XXXX-XXXX-XXXX-XXXX` (CR-C1).
- Typing is forgiving: case, spaces and dashes are ignored, `O` reads as `0`, and `I` and `L` read as `1`.
- It works only for the Admin who registered (CR-B4). Using it sets a new password, switches that Admin back on,
  signs out their sessions, and emails a new key; the old key stops working (CR-C6).
- After 5 wrong keys, recovery waits 15 minutes. Each wrong key is logged as `recovery_key_failed` (CR-C5).
