# Run Stats

An extension for the [Ironmon Tracker](https://github.com/besteon/Ironmon-Tracker) that saves how every run went and shows your stats inside the tracker: how far you get, what finishes you, where your time goes.

![Six of the stats pages, with example data](screenshots/stats.png)

## Install

1. In the tracker: gear icon → **Extensions** → **Install New Extension**.
2. Paste `https://github.com/devon-monzo/RunStats-IronmonExtension` and press **Install Extension**.
3. Open **Run History** in the list of extensions and enable it.

By hand: put `RunHistory.lua` in the tracker's `extensions` folder, then enable it the same way.

To update, open the extension in that list and press **Check for Updates**.

## Use

- **Gear icon → Run stats**, or **Stats** on the game over screen. L and R turn the pages.
- A run is saved when you press the tracker's **New Run**. It only follows games made by New Run from a settings file (`.rnqs`); ready-made ROMs from a folder are not recorded.
- If you go back in the game (closed without saving, a save state, "Retry the battle"), the run's progress goes back too: badges, knockouts, moves used. The time you spent still counts, and the battles you undid stay in `Battle History.csv`, marked `Undone`.
- Setting the attempts counter back is fine: runs are told apart by their game (`RunId` in both files), not by their number.
- Stats are kept per settings file. Runs from before you installed this can't be added.

## What it saves

Two files in the tracker's folder, which open in Excel (close them there before pressing New Run):

- `Run History.csv`: a line per run. Result, badges, Pokémon, stats, moves, what finished you (the move, Perish Song, poison, recoil...) and whether it was a critical or super effective hit, how much HP the foe had left, when you reached each badge, time per place, and more.
- `Battle History.csv`: a line per battle.

A run takes well under 1 KB plus about 0.2 KB per battle. Nothing is sent anywhere.

## Tested with

Ironmon Tracker 9.4.0 with Emerald and FireRed. Ruby, Sapphire and LeafGreen should work but haven't been tried.
