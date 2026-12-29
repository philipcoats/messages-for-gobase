# GoBase Plug-ins

Small, free Take66 Mac apps that add more cards to [GoBase](https://take66.ai/gobase). Each plug-in reads one source, **never changes it**, and writes one encrypted card file that only
your GoBase can open.

This is the source of the plug-ins you can download from take66.ai. It's published so you can check what they do,
build them yourself, and use them as an example of building your own GoBase plug-in. It's read-only: we don't take
pull requests. To report a security problem, see [SECURITY.md](SECURITY.md).

## Messages for GoBase

Shows your unanswered Messages conversations on a GoBase card: who wrote and when, and the unread count. Each line
opens the conversation in Messages (for a group chat, or when there's no address to open, it opens Messages).

**What it reads**
- `~/Library/Messages/chat.db`, read-only, after you choose the Messages folder in the setup step (or turn on Full
  Disk Access). Only the last 14 days by default (a setting), and only unread conversations you haven't answered.
  Unread reactions (tapbacks) count like messages. The card counts conversations; Messages' Dock badge counts
  messages, including ones you've answered or that are older, so the two can differ. Conversations with people who
  aren't in your Contacts are left out unless you show them (a setting).
- Contacts, to show names instead of phone numbers.

**What it writes**
- One card, `messages.json`, in GoBase's own iCloud Drive folder (`Modules/v001`), encrypted with a key GoBase gives
  the app when you click **Connect**. The key is kept in your Mac's Keychain.
- For each conversation: the name, the time, the unread count, and a link that opens it in Messages. For a one-to-one
  chat **that link contains the person's phone number or email address**. The card also has your Mac's name. All of it
  is inside the encryption. A card lists at most 200 conversations; its count includes them all.
- Message text is left out unless you turn it on.
- If Messages or Contacts can't be read, the card says so and lists nothing.

After **Disconnect…** nothing more is written, but while the app is open it still reads Messages for its own Card
Preview. To stop that, quit the app, or uninstall it.

**Use it on one Mac**

GoBase has one Messages card, and iCloud shows it on all your devices with GoBase. If this app is connected on two Macs,
each one replaces the other's card, so use it on one Mac only.

To switch to another Mac:
1. On the old Mac, choose **Disconnect…** in the app, or uninstall it.
2. On the new Mac, set up the app and click **Connect** on the Messages card in GoBase.
3. If the card's settings in GoBase say "Now written by a different app or device", click **Trust This Writer**.

**What it never does**
- Send, delete, mark as read or change anything in Messages or Contacts.
- Use the network. The source has no networking code; the card reaches your other devices through your own iCloud
  Drive. (The app isn't sandboxed, so this is a property of the code you can read here, not something macOS enforces.)
  **Check for Updates…** only opens the download page in your browser, where you can compare versions.
- Take a key that arrives by link from any app except GoBase signed by Take66 (team `5A3582GASE`). You can also paste
  a key yourself with **Add Key…**; that one is trusted because you chose to paste it.

## Remove it

Choose **Uninstall…** from the menu bar icon (or the app menu). It:

1. disconnects from GoBase, so the card says Disconnected (if GoBase's folder can't be reached, GoBase shows the last
   card until it goes out of date);
2. removes the key from your Keychain;
3. turns off Open at login;
4. resets all of its privacy permissions (such as reading Messages, and Contacts);
5. deletes its settings.

Then drag the app from Applications to the Trash, and remove the Messages card from your dashboards in GoBase. Its
files stay in GoBase's folder in iCloud Drive (`Modules/v001`) until you delete them. If a step couldn't be done,
the app names it so you can do it by hand. Your messages and contacts are never changed.

## Check a download

Every download is built by Take66 from a commit of this repository, signed with Take66's Developer ID and notarized by
Apple. The app's About window and its Developer page show the commit, with a link to it. GitHub locks each release
when it's published, so its file can't be changed afterwards. With the [GitHub CLI](https://cli.github.com), in
Terminal:

```bash
gh release verify-asset v1.0-42 ~/Downloads/MessagesforGoBase-1.0-42.dmg --repo philipcoats/messages-for-gobase
shasum -a 256 ~/Downloads/MessagesforGoBase-1.0-42.dmg
spctl -a -vv "/Applications/Messages for GoBase.app"
```

The first checks that the file is the one published in that release; the second should match the SHA-256 on the
release; the third should say `Notarized Developer ID` and `origin=Developer ID Application: … (5A3582GASE)`. These
checks show the file is the one Take66 published. They don't prove it was built from this source; to rely on the
source alone, build the app yourself.

## Build it yourself

Needs a Mac with Xcode 26 or later.

1. If the downloaded app is installed, quit it (menu bar icon › Quit) and move it out of Applications first. Both
   copies have the same bundle ID, so with two installed it's easy to open the wrong one, and links from GoBase may
   open the other copy.
2. Open `GoBasePlugins.xcodeproj`, choose the **Messages for GoBase** target, and under Signing & Capabilities pick
   your own team (the app keeps its key in a Keychain group tied to the signing team).
3. Product › Run runs the copy Xcode just built (in Xcode's DerivedData folder, not /Applications). To keep it, use
   Product › Archive, then Distribute App › Custom › Copy App, and put that copy in Applications. To see which copy
   is running, `pgrep -lf "Messages for GoBase.app"` prints its path; `codesign -dv` on that path should name your
   team.
4. Connect with **Add Key…**: GoBase's **Connect** button works only with the app signed by Take66. In GoBase, open
   the gear on the Messages card, copy the key, and paste it.
5. Run the tests: the **Messages for GoBase Tests** scheme, or
   ```bash
   xcodebuild test -collect-test-diagnostics never -project GoBasePlugins.xcodeproj -scheme "Messages for GoBase Tests" -destination platform=macOS CODE_SIGNING_ALLOWED=NO
   ```
   The tests use only made-up data. They never read your Messages, Contacts or Keychain.

A copy you build is signed with your team, so it keeps its own key, and macOS asks again for Messages and Contacts.
It reports build 2: the release script passes the number in `BuildNumber` to `xcodebuild`. To build the app in
Terminal with a download's number:

```bash
xcodebuild build -project GoBasePlugins.xcodeproj -scheme "Messages for GoBase" -configuration Release -destination platform=macOS -allowProvisioningUpdates DEVELOPMENT_TEAM=YOUR_TEAM_ID CURRENT_PROJECT_VERSION="$(cat BuildNumber)"
```

`Scripts/release.sh` makes the notarized download, on a Mac with a Developer ID certificate and a `notarytool` keychain profile.

## Layout

| Path | What's there |
|---|---|
| `MessagesForGoBase/` | The app. `ChatDB.swift` reads Messages, `GoBaseKey.swift` seals the card, `MessagesModule.swift` builds it. |
| `MessagesForGoBaseTests/` | Unit tests, with a made-up Messages database. |
| `Config/` | Entitlements and Info.plist. |
| `Scripts/` | `release.sh` (notarized disk image), `check-signature.py` (its signature check), `coverage.py` (how much of the reading, sealing and card-building code the unit tests run; windows and setup aren't measured). |
| `Examples/builds-card.py` | A small example card: failing GitHub Actions builds, written with GoBase's agent spec. Unencrypted: see the note at its top. |

## Writing your own plug-in

A plug-in is any app or script that writes a card file into GoBase's `Modules` folder in the format GoBase
publishes. You may describe yours as "for GoBase" or "made for GoBase", as long as its name doesn't conflict with
Take66's.

## License

MIT. See [LICENSE](LICENSE). © 2026 Take66 Software.
