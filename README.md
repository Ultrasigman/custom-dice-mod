# custom-dice-mod

Prototype for Steam build **2026.11.30-aa562bc**. Merge currency on the board to create d10, d12, and d20 dice. You can sell them at face value in the shop. Face 1 has the Bust effect, and all roll values count toward combinations.

| Merge | Result |
| --- | --- |
| Five 1 ¥ coins | One 5 ¥ coin |
| Four 5 ¥ coins | One d8 worth 20 ¥ |
| Three 20 ¥ d8 dice | One d10 worth 60 ¥ |
| Two 60 ¥ d10 dice | One d12 worth 120 ¥ |
| Two 120 ¥ d12 dice | One d20 worth 240 ¥ |

As with coins, dice must be unrolled to merge. Dice created from currency receive the face values listed above. In resumed runs, you can use dice bought in earlier versions and sell them at the regular price.

- The **d10** is a pentagonal trapezohedron with kite-shaped faces.
- The **d12** is a regular dodecahedron with pentagonal faces.
- The **d20** is a regular icosahedron with triangular faces.

Each die uses its own shape on the board and in the roll animation. The face preview shows every numbered face.

## Installation

Download `Custom-Dice-Mod-v0.1.N.zip` from **Releases**. Import it with Mod Manager, or close the game and extract it into your save folder. The archive installs `src/states/load.lua`. The updated Mod Manager lists it as **custom-dice-mod**.

- **Windows** uses `%APPDATA%\dice_have_no_eyes\`.
- **Steam Proton** uses `steamapps/compatdata/4535880/pfx/drive_c/users/steamuser/AppData/Roaming/dice_have_no_eyes/` in your Steam library.

To uninstall, finish any saved run containing a d10, d12, or d20. Close the game and delete `src/states/load.lua` from your save folder. The entry point loads the original game if patch preparation fails.
