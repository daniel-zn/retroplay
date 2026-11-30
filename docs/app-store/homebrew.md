# The homebrew test games

The App Store screenshots and the app tests use these freely licensed homebrew games, published by
their authors. They're never kept in git: `Scripts/fetch-homebrew.sh` downloads them (pinned by
commit or release and by SHA-256) into the `homebrew` folder of `RETROPLAY_TEST_GAMES`
(default `~/.local/share/retroplay/test-games/homebrew`), and `Scripts/app-tests.sh` runs it
before each run and copies them into the Simulator's library.

| File | Game | System | Authors | Licence | Source |
|---|---|---|---|---|---|
| `breakout.sfc` | Breakout (PVSnesLib example) | SNES | alekmaul, after Ulrich Hecht's SNES SDK example | MIT | [PVSnesLib 4.6.0 release](https://github.com/alekmaul/pvsneslib/releases/tag/4.6.0), `snes-examples/bin/breakout.sfc` |
| `sgdk-cube.bin` | SGDK "cube 3D" sample | Genesis | Stephane Dallongeville | MIT | [SGDK](https://github.com/Stephane-D/SGDK/tree/9f4df87e49539708adc2d399cedd9c289c7a7a27/sample/bitmap/cube-3D), `out/release/rom.bin` |
| `kleleatoms.bin` | KleleAtoms MD 1.2.1 | Genesis | Nightwolf-47 | MIT | [KleleAtoms-MD v1.2.1 release](https://github.com/Nightwolf-47/KleleAtoms-MD/releases/tag/v1.2.1) |
| `full_game.nes` | The nesdoug tutorial's full game | NES | Doug Fraker | MIT | [nesdoug/26_Full_Game](https://github.com/nesdoug/26_Full_Game), `BUILD/full_game.nes` |
| `The Hat Chooses the Wizard.gba` | The Hat Chooses the Wizard | Game Boy Advance | Corwin Kuiper and Gwilym Kuiper | MPL-2.0 | [agb example](https://github.com/agbrs/agb/tree/master/examples/the-hat-chooses-the-wizard), ROM from the [gbadev games database](https://github.com/gbadev-org/games/tree/master/entries/the-hat-chooses-the-wizard) |

Until 2026-11 the set held two Atari 7800 games, Black Forest and Side Bounce, in place of
KleleAtoms and The Hat Chooses the Wizard. Neither carries a free licence and Side Bounce is only
downloadable from a forum, so they were replaced. A game added here needs a free licence and a
download its authors publish.
