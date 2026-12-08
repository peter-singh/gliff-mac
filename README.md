# gliff-mac

A native macOS viewer for [gliff](https://github.com/omacom/gliff): it shows a
remote Hyprland session in a window and sends it your keyboard and mouse,
over ssh, with no open ports.

It speaks gliff's wire protocol (version 1, tested against gliff-server 0.4.3)
and decodes with VideoToolbox. A Metal shader recombines gliff's two H.264
streams into full 4:4:4 colour.

## Use

The remote machine needs `gliff-server` (`omarchy pkg add gliff`) and a
running Hyprland session; your ssh key must reach it.

```sh
./make-app.sh omarchy           # build/gliff-mac.app, with that host as the default
open build/gliff-mac.app
# or straight from the build:
swift build -c release && .build/release/gliff-mac omarchy
```

The app's version is `AppInfo.version` in `Sources/GliffKit/AppInfo.swift`;
make-app.sh adds the commit (shown in **gliff-mac → About**) and draws the
icon with `scripts/make-icon.swift`. It signs the app with your Apple
Development certificate when you have one (else ad-hoc), so the Accessibility
permission for system shortcuts survives rebuilds; `GLIFF_SIGN_IDENTITY`
picks another certificate, or `-` for ad-hoc.

**gliff-mac → Settings…** chooses the host of the window in front, and for
every window: mirroring a screen or a private screen, which screen to mirror,
full colour or low bandwidth, and the keyboard layout; saving reconnects the
windows it changes. Command-line options override Settings
for one run: `--headless` (a private screen sized to the window, at Retina
resolution), `--output NAME`, `--low-bandwidth`, `--layout gb[:variant]`.
(Private screens follow the window's size with gliff-server newer than
0.4.3; 0.4.3 cannot resize them on Hyprland's Lua config.)
When a private-screen session ends (quit, Disconnect, another host, or a
dropped link), the remote is locked: a private screen has no lock screen of
its own, so whoever connected next would find the desktop unlocked. Mirror
sessions can do the same with **Settings → Lock the remote on disconnect**
or `--lock-on-exit`. The lock runs on the remote after gliff-server exits,
so it needs nothing from the Mac at that point. It uses
`omarchy-system-lock`, or `loginctl lock-session` (which hypridle acts on)
where that is missing.
The remote's screens are switched on when connecting, so a screen that
powered off does not stream black; `--no-wake` skips that.
Your macOS keyboard layout is detected and its xkb keymap is compiled on the
server; `--us-keymap` skips that.

Keys: Command is Super, Option is Alt. Every key goes to the remote while the
window is focused, except Command-Q, which quits gliff-mac, and
Control-Command-F (full screen). **Shift+Esc** releases the keyboard to
the Mac (the title says so); click the picture to capture it again. While it
is released, the app's own shortcuts work: Command-, opens Settings and
Command-R reconnects.

macOS keeps some shortcuts for itself (Command-Space for Spotlight,
Command-Tab for the app switcher), so by default they never reach the remote.
Tick **Settings → Shortcuts: Send ⌘Space, ⌘Tab to the remote** (or pass
`--system-shortcuts`) to send them too, so Super+Space opens Omarchy's
launcher. This needs **System Settings → Privacy & Security → Accessibility**
for gliff-mac; macOS asks the first time. It applies only while the window is
in front and has the keyboard: Shift+Esc gives Command-Tab back.

Full screen: the green button, **View → Enter Full Screen** or
Control-Command-F. The picture keeps its shape, with black bars if the screen's
differs; a private screen resizes to fill it (with a gliff-server newer
than 0.4.3, as above).

Several machines: **Connection → New Window…** (Command-N) or **Open Host**
opens another host in a window of its own. Both offer the hosts used lately
and the aliases in `~/.ssh/config`. Each window has its own session; the
Mac's clipboard goes to the remote of the window in front. The windows open
when you quit are reopened at the next launch (a host on the command line
opens just that one), each at its own remembered place. Command-N, like the
other app shortcuts, works once the keyboard is released or from the menu bar.

**Connection** menu: **Reconnect** drops the stream and connects afresh,
**Disconnect** ends it and leaves the window open, and **Switch Host…**
connects to another machine with the same settings (and remembers it).
Once something has streamed, or while other windows are open, a failed
connection leaves the window disconnected instead of quitting. **Connection → Screen** lists the
remote's screens (asked of Hyprland over ssh after connecting, since
gliff-server 0.4.3 names only the one it streams): pick one to mirror it,
**Focused Screen** to follow focus, or **Private Screen**. The choice is
that window's own (Settings has the default for new windows), is
remembered with it, and reconnects.

Clipboard: text and images copy both ways, as in gliff. Nothing is sent
until something is pasted; screenshots (TIFF) go over as PNG. File copies
are not forwarded yet.

Trackpad: pinch to zoom the remote screen around the pointer (Hyprland's
cursor zoom), double-tap with two fingers to zoom 2× or back, and swipe
left or right with three fingers to change workspace. Three-finger swipes
reach the app only when System Settings → Trackpad → More Gestures →
"Swipe between pages" includes three fingers. Zoom is undone on quit;
**View → Trackpad Gestures** turns all of this off.

Drop files or folders from Finder onto the window to copy them into
`~/Downloads` on the remote (over scp, as the ssh user). Nothing there is
overwritten: a taken name becomes "name (2).ext".

Caps Lock and Num Lock follow the Mac when the window gains focus, with a
gliff-server newer than 0.4.3 (older servers do not offer it, and nothing is
sent).

If the connection drops after it was up, the app reconnects on its own
(after 1, 2, 4, 8, 15 then 30 seconds), saying "reconnecting…" in the title.
It stops instead when the host ends the session or the server is
incompatible, and shows the countdown over the picture.

**View → Show Statistics** (or `--stats` for one run) overlays the stream's
size and colour mode, frames per second, bitrate, ping, decode time,
keyframes and decode errors. `GLIFF_MAC_DEBUG=1` logs clipboard traffic,
statistics and status changes to stderr.

## Not yet

Copying files, a configurable release hotkey, and several machines open at
once.

## Tests

```sh
swift test   # protocol bytes vs gliff's own test vectors, framing, CBOR,
             # Annex B, the Metal shader vs the CPU reference, VideoToolbox decode
.build/debug/gliff-mac --probe --frames 5 --png out.png HOST           # live: decode, save a frame
.build/debug/gliff-mac --probe --frames 1 --move 300,400 --type abc HOST
.build/debug/gliff-mac --quit-after 2 --png window.png HOST            # the window, captured
.build/debug/gliff-mac --self-test-input DIR HOST    # posts keys, Shift+Esc, a click; snapshots to DIR
                                                     # (types "abc" then Backspaces: run it on a lock screen)
.build/debug/gliff-mac --self-test-menu HOST         # Disconnect, Reconnect, Switch Host from the menu
.build/debug/gliff-mac --self-test-windows HOST      # a second window: clipboard follows focus, then closes
.build/debug/gliff-mac --self-test-full-screen DIR HOST  # Control-Command-F in and out; snapshot to DIR
.build/debug/gliff-mac --self-test-about DIR HOST    # opens About, logs its text, snapshot to DIR
.build/debug/gliff-mac --self-test-screens HOST      # picks another screen, then the focused one
# Command-Space, Esc, Command-Tab, Command-Q through macOS; needs the
# installed app (it holds the Accessibility permission):
open -W -n -a /Applications/gliff-mac.app --stderr log.txt --args --system-shortcuts --self-test-system-keys
swift scripts/make-icon.swift AppIcon.icns icon.png  # the icon, plus a 1024 px preview
```

## License

MIT, see [LICENSE](LICENSE). gliff-mac speaks the protocol of
[gliff](https://github.com/omacom/gliff) but contains none of its code.
