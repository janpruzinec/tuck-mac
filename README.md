# Tuck

Tuck your Mac in your bag. Tuck keeps your MacBook working with the lid closed while you commute, on your phone's hotspot, and puts everything back to normal when you arrive.

## Install
1. Unzip `Tuck.zip` and drag **Tuck** to your Applications folder.
2. Tuck is not from the App Store, so the first time macOS blocks it. Do this once: double-click Tuck, click **Done** (never "Move to Trash"), then open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Tuck, enter your Mac password, and click **Open Anyway** again. (On older macOS: right-click Tuck → Open → Open.)
3. A small bag icon appears in the menu bar. Click it.

## First run (one screen)
1. **Pick your hotspot** from the list of saved Wi-Fi networks (the one named after your iPhone).
2. **Type the hotspot password** (optional). On your iPhone: Settings → Personal Hotspot. Turn on **Allow Others to Join** and leave it on. Tuck keeps the password in your Mac's Keychain, in its own item, and never shows it again. If you skip it, Tuck asks later when joining fails.
3. Press **Finish setup**. macOS asks for your Mac password (or Touch ID) **once**. That lets Tuck turn "stay awake with the lid closed" on and off. It adds one tiny rule that allows only two commands: `pmset -a disablesleep 0` and `pmset -a disablesleep 1`. Nothing else. Tuck never sees or stores your Mac password.
- After that, Go, Stop and the automatic rules never ask again. You can skip this step; macOS then asks for your password each time. **Let Tuck switch sleep without asking** turns it on or off later.

Checklist, shown on the setup screen:
- On iPhone: Allow Others to Join → on.
- On Mac (optional tip): Wi-Fi settings → Ask to join hotspots → Automatic. The setup screen has an **Open** button for it.
- Close the lid and go.

## Using it
- Press the big round button: **Go** becomes **On the go**. Tuck joins your hotspot and lets the lid close. The screen stays on until you close the lid. Press again to stop.
- If the hotspot is not found, Tuck keeps trying for about 30 seconds and says "Hotspot not found". On your iPhone: Personal Hotspot → Allow Others to Join.
- If Tuck needs the hotspot password (or it is wrong), a small box appears: type it and press **Save & join**. **Change hotspot password** sits under the hotspot name in the main panel.
- When you close the lid while On the go, Tuck turns the screen off within a few seconds (with lid-sleep off, a MacBook would otherwise leave it lit behind the lid). The keyboard light goes off with the lid.

## Stop automatically (main panel › Stop automatically)
- **When I plug in the charger, stop On the go** (on). Plugged in means home or office.
- **Stop when I connect to:** your own list of Wi-Fi networks (home, uni, office…). Add them with **+ Add network** or **Add current network**, remove with ×. Names must match exactly (curly and straight apostrophes count as the same). Your hotspot never stops Tuck, even if listed. An empty list does nothing. Needs Location access, which macOS requires to read the Wi-Fi name.
- **When I unplug and my hotspot is near, offer to go** (off). Shows a notification "Start On the go?". It never starts by itself.

Without the one-time setup, a rule cannot restore sleep silently. Tuck then turns the screen off and shows "tap to restore normal sleep". Tap it and enter your password.

## Safety
- **Sleep if dangerously hot** (on): only when macOS reports a critical temperature twice in a row. A warm Mac is fine. Tuck then sleeps the Mac.
- **Sleep below 15% battery** (adjustable 10 to 30) when not charging.
- These checks keep running with the lid closed. With the one-time setup, normal sleep returns at once. Without it, Tuck restores it when you open the lid and enter your password.
- Quitting while On the go asks whether to restore normal sleep. On launch, if the Mac is still set to stay awake and Tuck didn't start it, Tuck offers to restore.

## Make sure normal sleep is back
Menu bar icon: outlined bag = normal, filled bag = On the go. The status line says "Normal sleep" when all is well. For a check, open Terminal and run `pmset -g | grep SleepDisabled`: it should show 0. To fix by hand: `sudo pmset -a disablesleep 0`.

## Heat warning
A closed Mac cannot cool well. **Do not run Tuck in a sealed bag under heavy load** (video calls, builds, games). Leave the bag open or put the Mac in a sleeve with airflow, and keep the heat switch on.

## Build from source
`./build.sh` (needs Xcode command line tools) makes `build/Tuck.app` and `build/Tuck.zip`. `Tuck --selftest` runs the logic tests against a fake Mac.

## Licence

MIT
