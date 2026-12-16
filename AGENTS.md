# Agent notes

## After every change: install and reload so it can be tested right away

Whenever you change anything under `package/` (QML, config, tools), finish by
installing the widget and restarting Plasma, without being asked:

1. Install the package.
   - Only QML/config/Python changed: just upgrade it, no rebuild needed:
     ```sh
     kpackagetool6 -t Plasma/Applet -u package
     chmod +x ~/.local/share/plasma/plasmoids/com.local.spicylyrics/contents/ui/tools/*
     ```
   - Native bridge (`src/`) or bundled tools changed: run `./install.sh`
     (does the build and the upgrade).
2. Reload Plasma so the new QML is actually loaded (a running `plasmashell`
   keeps the old QML in memory, so installing alone changes nothing visible):
   ```sh
   kquitapp6 plasmashell; while pgrep -x plasmashell >/dev/null; do sleep 0.3; done
   kstart plasmashell
   ```
3. Confirm `pgrep -a plasmashell` shows it running again, and tell the user
   it has been installed and reloaded.

Do any building, test harnesses and scratch output under
`/mnt/data/Users/Open/tests/` (disk space), not in the repo.
