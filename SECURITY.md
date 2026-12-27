# Security

## Reporting a problem

Please email support@take66.ai with "Security" in the subject. This repository is read-only, so it has no issues
or pull requests.

## What the app is allowed to do

Messages for GoBase is signed with Developer ID, notarized by Apple, and runs with the Hardened Runtime. It isn't
sandboxed, because a sandboxed app can't read the Messages database even with your permission. Its entitlements
(`Config/MessagesForGoBase.entitlements`) are only:

- **Contacts**, for names on the card.
- **A Keychain group** of its own, for the key GoBase gives it.

It never disables library validation. The source has no networking code (**Check for Updates…** only asks
macOS to open the download page in your browser). Because the app isn't sandboxed, that's
something you can check in this source, not something macOS enforces.

## How it protects what it reads

- `chat.db` is opened read-only. Only recent messages are read (14 days by default), for unread, unanswered conversations.
- Until GoBase gives it a key, the app writes only an empty card. After that the card is sealed with HPKE to GoBase's
  public key, so only your GoBase can open it, and another app can't write a card GoBase would accept.
- Message text is off by default. Turning it off, hiding unknown senders, or turning Contacts off takes effect for the
  next card written (until then GoBase keeps showing the card it has), even if a read was already running or a write was waiting. Permissions are checked again when a read
  finishes and before every write. Without Contacts the card asks for it instead of showing phone numbers, and names
  read before are forgotten.
- The text shown, the time and the count come from the same messages: unread, not answered, in the look-back. In a
  group without a name, the person named is the one who wrote the text shown.
- A sender gets a contact's name only when the phone number matches with its country code. A contact saved without a
  country code matches that number in any country (on a Mac set to a +1 region, ten digits mean a +1 number).
- The encrypted card holds each one-to-one sender's phone number or email address, in the link that opens the
  conversation, and the Mac's name.
- If Messages or Contacts can't be read, the card shows an error and no conversations. If the Keychain can't be read,
  nothing is written and the card in GoBase stays as it was.
- The Activity Log in the app is shown only on this Mac. In the macOS system log, the app writes its setup state as
  yes/no and a few fixed status lines (no names, numbers, message text, paths or key); everything else, including
  every Activity Log line, is marked private, so macOS redacts it.
- The `gobase-plugin://` link that carries the key is accepted only from GoBase signed by Take66 (team
  `5A3582GASE`). A pasted key is accepted too, and is removed from the clipboard 30 seconds later if it's still there.
- The app writes only to GoBase's own `Modules/v001` folder in iCloud Drive
  (`~/Library/Mobile Documents/iCloud~ai~take66~gobase/Documents/Modules/v001`). Before every write, read and
  delete it checks that the path is exactly that one and that every folder on the way, from `Mobile Documents` down,
  is a real folder, not a link. It makes only those two folders, one at a time, and only ever deletes its own two old
  files, and only when they are ordinary files.
- GoBase's answer file is read only if it's an ordinary file of at most 64 KB (never through a link). Once there's a
  key, only GoBase's encrypted answer counts, and its text is shortened before it's shown. An answer that's missing,
  unreadable or not in the expected form never counts as accepted.
- An unencrypted "key removed" answer could have been written by any app, so it never deletes the key. The app shows
  it, and you decide whether to Disconnect.
- Disconnect stops all writing at once; the app still reads Messages for its own Card Preview while it's open. If the Keychain won't delete the key, the app says so; at every start it
  deletes the key again before reading it, and nothing is written until you connect again. Uninstall keeps that one
  setting when the key couldn't be deleted.
- Releases are built, signed and notarized on Take66's Mac, only from a commit that is already in this repository, and
  the app records that commit. The signing certificate is never on GitHub.
- `Scripts/release.sh` refuses a build whose signature doesn't have exactly the expected team, bundle ID and
  entitlements (`Scripts/check-signature.py`, which tests itself first).
- A refresh request from another app can force at most one update every 15 seconds.
