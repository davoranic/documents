# Documents

A shelf of saved document links, for the Mac.

    swift build -c release     # the program
    swift test                 # the shelf file's rules
    ./install.sh               # puts it in /Applications and connects Claude
    open /Applications/Documents.app

## What it does

The shelf holds links to documents. Paste one in, or drag it onto the list, and
it stays until you take it off. Each one shows its name and the site it is on;
unnamed links are given their real name the first time they are loaded, read
from the page's own title.

Opening a document shows it in its own window, with back and forward, reload,
and Open in Safari. The window measures what the screen actually has free once
the shelf has stepped aside — the shelf stands in a corner, so what is left is
an L, and a window is not an L; the taller space beside it and the wider space
below it are both measured and the larger is taken. The same gap is kept from
the edges of the screen as between the document and the shelf, and each
document after the first steps in from the last, so nothing sits flush against
anything else. While any document is open the shelf shrinks to a small
panel in the top right corner of the screen and floats above the windows, so it
stays to hand; when the last document closes it goes back where it was.

The shelf is the same shelf at both sizes — the same title bar, toolbar and
list — drawn more closely when it stands aside: the site under each name gives
up its room, the lines between the documents go, and the rows draw in.

That change is one movement, and it does not happen while the window is
moving. Opening a document: the shelf changes form where it stands, then its
window travels to the corner, and the document fades in beside it as the shelf
arrives. Closing: the window comes home first, then the shelf changes back.

Everything moves on one curve, eased at both ends. An ease that only slows at
the end starts at full speed, and however short it is, that beginning reads as
a snap.

The document window keeps out of it. It fades in, at the size it was given,
and fades out again — it never changes size while it can be seen, because it
holds a web page, and a page laid out at one size and then shown at another
moves its content across the window to suit.

A document window is for reading the document, so the bar the site puts above
it — its title, your account, Start chat, Share — is kept out of view. That
happens only on the document itself, never on a sign-in page or anywhere a link
leads. ⌘⇧B, and Settings, turn it off.

A Claude document gets four buttons of its own in its footer: Edit, Share,
Copy link and Show latest, with when it was last opened or saved on the shelf.
On a Claude Docs document they continue Claude's own row of tools at the foot
of the page, in the place of Claude's Ask Claude button, which is hidden; on
other documents they sit in the bottom right corner. Edit opens Claude's chat
for the document in a panel on the right of the same window, with the document
still in view on the left; the divider moves, and the panel closes with its ✕
or with Edit again, loading the document again so the version Claude has just
made is the one in view. Show latest does that at any time. Share presses
Claude's own Share button, and is greyed out where Claude does not offer it.
Links followed out of the chat open in a document window of their own, and
nothing in the document's side of the window can leave the document for
Claude's chat or app pages: Claude's own Ask Claude and Chat with Claude open
the panel instead.

Search narrows the list. Removing is undone with ⌘Z. ⌘N adds a link, ⌘O opens
what is selected.

The first time a document window opens a site you sign in to, sign in there
once; the window keeps you signed in after that.

## Screens

On a Mac with more than one screen, the shelf decides where things go.
Documents open on the screen the shelf is on, beside it, and stay there — a
document never moves from one screen to another once it is open, and the shelf
never tucks itself onto a screen it was not already on. Where the small shelf
was last left is remembered per screen, so it goes back to its corner on the
screen it is on rather than flying to the one it was on yesterday.

Nothing here asks macOS for the "main" screen. That is the screen the keyboard
is attending to, which is wherever you last clicked — so a document asked for
by Claude while another app had the focus would have opened on whichever screen
that app happened to be on.

⌘0, or Window ▸ Documents, brings the shelf back if it has been closed.

## Settings

⌘, opens Settings, in the Mac's own two-tab shape.

**General** — whether documents open in a window here or in your web browser,
and whether the site's own navigation is hidden.

**Connectors** — a switch for each app that can use the shelf: Claude Code, the
Claude desktop app, Windsurf and Cursor. Switching one on registers
`documents-mcp` with that app, so its assistant can save links here with their
real names, list what is saved, rename a link, and open a document in a window
on your Mac. The app's own settings file is otherwise left exactly as it was,
and a copy of it from before the shelf first touched it is kept beside it.

There is no Appearance tab. Choosing a look was the design system's job; here
the Mac decides.

## What it is made of

AppKit and SwiftUI for the windows, menus, lists and sheets. WebKit for the
documents. SF Symbols for the pictures.

No colour, text size or corner radius is chosen anywhere in this app. Light and
dark, the accent colour, Increase Contrast, Reduce Motion and the system text
size are the Mac's to decide, and the app follows them.

    Sources/DocumentsCore/
      Store.swift      the shelf file, shared with the connector
    Sources/DocumentsApp/
      App.swift        the app, its menus, and where the shelf sits
      Shelf.swift      the list of documents and everything that can be done to one
      Browser.swift    document windows, and looking up a document's name
      Settings.swift   the Settings window
      Connectors.swift connecting other apps to the shelf
      Socket.swift     where the connector reaches a running app
      OfflineCopy.swift saving and showing a document's offline copy
    Sources/documents-mcp/
      main.swift       the connector: an MCP server Claude starts

## The shelf file

Everything is kept in one file, `links.json`, which `SHELF_DATA` names; the app
bundle sets it in its `Info.plist`.

Other programs write to that file too, so every change takes the `links.lock`
file lock, reads the latest contents, and swaps the new file in by renaming
`links.tmp`. The shelf looks again every two seconds, so a link saved elsewhere
turns up on its own.

The file is written in the same shape every program that touches it writes, down
to the spacing and the order of the fields, so no one's turn at it churns the
file. `swift test` holds that shape, along with the rules for what counts as a
link and how a page title becomes a document's name.

## Offline copies

Each document opened in a window is kept as a read-only copy, in `Offline
copies` in the app's Application Support folder (one folder per shelf file,
never beside the shelf file itself), so it can be read with no connection. A
copy is a web archive of the frame that holds the document on Claude's page,
without its scripts, and is shown with scripts off: a faithful picture of the
document as last seen, not a working page. The document's version is part of
that frame's address, so a copy is saved again only when the version changes.

The folder and its files are for the owner alone (0700 and 0600), named by a
digest of each address, kept out of backups, and never meant for the repository
or iCloud. A copy may take 25 MB and all of them 500 MB, the ones opened
longest ago going first; a copy goes when its link leaves the shelf, and all of
them go when copies are switched off in Settings. `DOCUMENTS_NO_NETWORK=1`
makes a test run behave as if the Mac had no connection.

## Where it lives

`./install.sh` builds the program, assembles the bundle, and puts it in
`/Applications/Documents.app` — one app, in the place the Mac expects an app to
be. The shelf file the app reads is written into the bundle as it is built, so
it reads the same links whether it is opened from the Finder or run from a
shell. The script finishes by pointing Claude Code's connector at the copy it
has just installed.

## The connector

`documents-mcp` is a separate program in the app bundle. Claude starts it and
talks to it over stdin and stdout, one JSON-RPC message per line. It reads the
same shelf file, and for `open_document` it hands the link to the running app
over a local socket — `~/.documents-shelf.sock`, or `~/.documents-shelf-swift.sock`
when another Documents app already holds the first.

## Taking its own picture

    Documents --shot shelf.png [--small] [--add] [--rename]

Only the window's frame comes out: macOS draws SwiftUI's own content somewhere
the app cannot read back, so a real picture needs Screen Recording permission
and `screencapture`.
