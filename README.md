# CLInt

```
   .---.
  / o o \    
  | \_/ |      "Hello. I'm your new friend, CLInt."
  |/\/\/|
```

Meet CLInt. He's a full-screen launcher for games and videos on
Windows. Designed for speed and simplicity, he's here to help.

## A content loader that won't make you sick and kill you

A minimalist interface with configurable tabs to load the following:

- **STEAM GAMES** — scans Steam's appmanifest and
  launches via `steam://`. Non-Steam shortcuts from `shortcuts.vdf` work
  too, mixed in with the rest or — with **SETTINGS → Game settings →
  Non-Steam games at bottom** turned on — in a NON-STEAM GAMES section of
  their own below the Steam ones.
- **LOCAL GAMES** — launches `.lnk` shortcuts from a configurable folder,
  tracking the game by its target exe.
- **VIDEOS** — a folder browser that plays video files, in CLInt's own
  player or whatever you normally use. Half-watched videos are remembered
  and rise to the top, and finishing an episode queues the folder's next
  one under UP NEXT. Both sections can be turned off in Video settings.
  A folder on an external drive that isn't plugged in says so; plug the
  drive in and come back to the tab, no restart needed.
- **SETTINGS** — deep app customisation,
  persisted to `data\settings.json`.
  
## How to Install

Download this folder as a ZIP. Extract anywhere and run `Install.bat`.
Answer its few questions with the arrow keys and Enter; it creates a
desktop shortcut (the icon is staged to `%LOCALAPPDATA%\CLInt`) and
opens CLInt when it finishes.

The folder stays simple: everything you'd run yourself sits at the top
(`Install.bat`, `Uninstall.bat`, and `Launch.ps1`, which starts CLInt
without the shortcut). The app's code lives in `app\` and your settings
and history in `data\` — nothing there needs touching by hand.

Tabs are set up on CLInt's first launch, and can be configured or changed 
later in SETTINGS.

## How to Uninstall

Run `Uninstall.bat`. It stops CLInt and the hotkey, removes the desktop
shortcut, startup entry and staged icon, and asks whether to keep your
settings and history (kept by default, so a reinstall picks them straight
back up). Delete the folder afterwards if you want CLInt gone completely.

## TDP – Motion Assistant support (for WIN GPD Devices)

  Built-in support for machines with GPD Motion Assistant. RB
  cycles between default and per-game wattage profile, applied with
  Motion Assistant's bundled `ryzenadj` (works unelevated because its
  driver is already loaded), re-asserted just after the game starts
  (Motion Assistant's own auto-TDP would otherwise override it moments
  in) and restored when the game exits. Motion Assistant also pulls the
  wattage back to its own whenever a game draws more than that, so while the
  game runs CLInt puts the game's wattage in Motion Assistant's current
  general profile too, and puts your own values back afterwards. Stored in
  `data\tdp-settings.json`.

  The same cycle also has a row in the **Y** menu — **TDP: default / 12W /
  15W / 18W / 5W** — which says where the game currently sits and steps on
  each time you press A, so you can see the setting rather than remember it.
  RB stays the quick way round. Games Motion Assistant has its own profile
  for keep their `[MA profile]` tag and are left to it. 
  
  This feature is auto-detected and hidden if Motion Assistant is not installed.

## Video profile – Motion Assistant support (for WIN GPD Devices)

  CLInt's own player is a PowerShell window, so Motion Assistant gives it
  your `powershell` profile — a profile made for VLC never applies to it.
  **SETTINGS → Video settings → Motion Assistant profile** picks one of
  your Motion Assistant profiles (A steps through them) to use instead
  while a video plays: fans, TDP, everything in it. For the length of the
  film CLInt puts that profile's contents in place of your `powershell`
  profile, then puts your own file back as the player closes, along with
  the TDP you had before. If anything crashes mid-film, the next CLInt
  start puts it back.

  It's shown only when Motion Assistant has a profile for PowerShell. A
  change made in Motion Assistant's own window while a video plays is lost
  when the film ends, because it lands in the borrowed copy.

## Gyro – Motion Assistant support (for WIN GPD Devices)

  Per-game gyro aiming, for handhelds whose Motion Assistant provides it.
  Press **Y** on a game: the **Gyro: on/off** row toggles it in place, and
  the game's row in the list carries a `[GYRO]` tag while it is on. Gyro
  switches on as the game starts and off again when it exits, so it is on
  only for the games you asked for.

  While gyro is on, a **Gyro type** row underneath shows what the gyro
  moves — **mouse** or **right analog stick** — and picking it switches to
  the other. Both choices are remembered per game. Mouse suits games with
  mouse aiming; the analog stick (a virtual controller's) suits
  games that only read a controller. Stick mode is Motion Assistant's own
  virtual-controller mode, so it needs the ViGEmBus driver Motion Assistant
  installs; with HidHide and Auto Cloak set up too (see the gyro button
  section below), your physical controller is hidden from the game while
  the virtual one stands in for it.

  A **Gyro button** row underneath that says what the gyro waits for:
  **always on**, or only while the **left**, **right** or **either** trigger
  is held down. Picking the row steps through those four, and holding a
  trigger to aim is usually far easier to control than a gyro that never
  stops.

  One pairing has an extra requirement: the gyro button combined with
  **stick mode**. Stick mode connects a second, virtual controller, and with
  two identical controllers visible Motion Assistant watches the wrong one
  for the trigger — the gyro simply stays still. Motion Assistant solves
  this itself by hiding your physical controller while the gyro runs, but
  that needs its **HidHide** driver installed (the installer is in Motion
  Assistant's own `drivers` folder, next to ViGEmBus; restart Windows after
  installing) and its **Auto Cloak** checkbox ticked (on Motion Assistant's
  gyro tab, in the physical-controller settings group — ticking it takes
  effect immediately). CLInt checks for both and says so, when you pick the
  pairing and again on the launch screen, if it would not work; mouse mode
  and always-on need none of this. A side effect you may notice: games and
  Steam see one controller instead of two while the gyro is on — that is
  the fix working.

  This is Motion Assistant's own trigger setting, with one thing to know
  about it: **Motion Assistant only starts watching the triggers when it
  itself starts up**, reading them from its current general profile. CLInt
  handles that for you: it puts the trigger in that profile, and when Motion
  Assistant is already running (so it read the profile too early to see it),
  CLInt restarts Motion Assistant on the spot — a couple of seconds, done
  before you launch anything. Because Motion Assistant runs as administrator,
  the very first time this happens CLInt asks to set up a small Windows
  scheduled task (`CLIntMARestart`) and Windows shows one permission prompt;
  say yes once and every restart after that is automatic and silent. Decline
  it and the old way still stands: the trigger takes effect the next time
  Motion Assistant is started, and the launch screen says so while that is
  still pending. If no game uses a trigger any more, the profile gets its
  original setting back; so does uninstalling CLInt (which also removes the
  scheduled task), and a trigger you set in Motion Assistant yourself is
  left exactly as it is. It also needs a controller selected in Motion
  Assistant (a handheld's built-in pad counts) — with none selected it has no
  trigger to watch and the gyro stays still.

  It works by flipping Motion Assistant's own `AutoSimulate` switch (and,
  for the mode and the trigger, its `simulateType`, `customButton5` and
  `customButton6` keys) in the profile it is going to apply for that game —
  its per-game profile if it has one, otherwise whichever general profile is
  currently selected — and putting the previous values back afterwards.
  The gyro touches nothing else in that profile, so fan curves and GPU
  settings are left exactly as you had them (a wattage set for the game is
  borrowed the same way — see TDP above). Motion Assistant is only ever
  restarted for the trigger case above — never for switching gyro on or off
  or changing its type. Your choices per game live in
  `data\gyro-settings.json`.

  Switching gyro back off works the same way round: when you return to the
  menu, Motion Assistant applies the profile for CLInt itself, so CLInt
  makes sure that one has gyro switched off. Motion Assistant checks which
  program is in front every few seconds, so gyro can stay live for a moment
  after a game closes.

  If gyro is already switched on in Motion Assistant, CLInt leaves it
  alone — mode and trigger included — rather than switching it off after a
  game.

  This feature is auto-detected and hidden if Motion Assistant is not installed.

## Video player

Videos open in CLInt's own player, unless you switch back to your usual
one under **SETTINGS → Video settings → Video player**.

The built-in player needs VLC installed — it plays through VLC's engine
without ever opening the VLC window. No VLC and that row says so, and
videos open in your usual player instead. Nothing else to install.

Fullscreen and controller-driven: A pauses, B returns to CLInt, the D-pad
seeks and sets volume (up to 150%), X cycles subtitles, Y audio tracks,
and LB/RB step through the folder's other episodes. It remembers where you
stopped. The menu key works mid-film too: press it to pause and put CLInt
away, press it again to bring the film back — as does clicking CLInt on
the taskbar.

With a mouse or touchscreen, move the pointer and the play bar appears:
click anywhere on it, or drag along it, to jump straight to that point in
the film. The pointer hides again after a few seconds of stillness.

On a desktop, **F**, **Alt+Enter** or a double-click (or double-tap) on
the picture drops the film into a resizable window, and the same three
take it back to fullscreen. While the film is windowed it stands in for
CLInt entirely — the menu hides rather than loitering behind the window,
and comes back when the film does. The mode carries across, both ways: a
windowed CLInt opens films windowed, and however the film is left when it
ends is how the menu returns. The choice is remembered — leave CLInt
windowed and it starts windowed next time too (the SETTINGS toggle and
the in-film toggle both save it). The place carries across with it: the
film opens in the very frame the menu occupied, so it reads as one window
changing what it shows, and wherever the film's window is dragged to is
where the menu comes back.

Menu and film share one taskbar button, with CLInt's own icon.

Subtitles start off. **SETTINGS → Video settings → Subtitles on by
default** turns them on, and works both for an `.srt` sitting beside the
video and for tracks built into the file itself. X switches between them
either way. While the bar along the bottom is showing, subtitles move up
to sit above it, and drop back when it goes.

Pick a subtitle or audio track with X or Y and CLInt remembers it for
that video: open it again and it comes back the way you left it,
subtitles switched off included. That choice wins over Subtitles on by
default for that one video.

Stopping when the credits roll counts as watching to the end — the play
is recorded and the next episode queues under UP NEXT. **SETTINGS →
Video settings → Counts as watched at** sets where that kicks in (95% of
the video by default; 100% means only the very end counts).

UP NEXT works out the next episode from the last one you finished, so
watching a series out of order can leave it offering something you have
already seen — most obviously at the end of a run, where everything after
the last episode you happened to finish is already watched. **Y** on that
row and **Remove from up next** clears it away. It is only that one
suggestion: finish anything else in the same folder and the show works out
its next episode again from scratch, so a rewatch later on starts clean
with nothing to undo.

## Recently played

Games you have played sit in a RECENTLY PLAYED section at the top of their
tab, newest first, above the A-Z list. "Recently" is the last **7 days** by
default — **SETTINGS → Game settings → Counts as recent for** steps that
through 1, 3, 7, 14 and 30 days, or no limit at all if you would rather the
section simply kept everything. A game drops back into A-Z by itself once
it has been left alone for longer than that, and playing it again puts it
straight back on top.

One can be sent back early: **Y** on it and **Remove from recently played**.
Nothing else about the game changes, and playing it again brings it back.

The whole section can be switched off under **SETTINGS → Game settings →
Recently played first**.

Steam games count whether or not CLInt launched them: alongside its own
record CLInt reads the "last played" stamp Steam keeps for each game, so a
session started from Steam itself, or from a desktop shortcut, still shows
up. Steam syncs that stamp between machines, so a game played on another PC
appears here too, as long as it is installed here as well. Shortcuts in a
LOCAL GAMES tab have no such stamp anywhere, so those count only when
launched from CLInt.

## Controls

D-pad or left stick up/down to move, left/right to switch tabs,
A/Enter to launch, B to go back/quit, RB to cycle TDP for the
highlighted game, and Y for the highlighted item's options. Quitting
asks first, with Yes on top: B then A closes CLInt, and B again
cancels the prompt.

The controller is read natively via XInput. Keyboard works too — the
on-screen prompts name gamepad buttons, and **SETTINGS → Button hints**
switches them to keyboard keys.

The mouse works as well: hover to highlight, click to launch, right-click
for the highlighted item's options, click a tab name to switch to it.
Mouse can be turned off, if required, under: **SETTINGS → Mouse support**.
**SETTINGS → Change tabs on hover** (off by default) drops the click from
that last one: tabs then switch as soon as the pointer rests on them.

## Item options

**Y**, **M** on the keyboard, or **right-click** opens a short menu for
whatever is highlighted.

A game in RECENTLY PLAYED can be removed from that section, its TDP and gyro
set (on machines with Motion Assistant), and Steam games can be uninstalled
from here, without leaving CLInt. Videos get
their play count changed — up, down, or back to zero — and a part-watched
one can be marked as completed (a play is recorded and the resume position
cleared, so the next episode queues under UP NEXT) or just have its resume
position cleared. A video sitting in UP NEXT can be removed from that
section, for when it suggests an episode already seen.

Any file or folder in a VIDEOS tab can be **deleted** from the same menu.
CLInt always asks first, with **No** highlighted. On a drive with a Recycle
Bin it goes there and can be brought back; on a USB stick, memory card or
network folder, or when it is bigger than the Recycle Bin allows, it is
deleted for good, and the question says so.

## HotKey

A global hardware key that opens/hides the CLInt menu from anywhere. Can
be set up when running the installer or found under **SETTINGS → Menu key**.
It requires AutoHotkey v2, which either side will install for you. Skipping 
it entirely is fine; the desktop shortcut does the same job.

Press it and nothing happens? **SETTINGS → Menu key** shows whether it is
bound; the tray icon's tooltip names the key too.

## Launch at startup

**SETTINGS → Launch at startup** (off by default) opens CLInt by itself
when you sign in to Windows. The desktop still shows for a few seconds
while Windows finishes starting up — then CLInt takes the screen.
Turning the toggle off removes the startup entry again, as does
uninstalling.

## Updating

**SETTINGS → Check for updates**, then press A. Git installs update via
git pull. Optionally check for new updates on launch.
