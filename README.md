# Sorted for WoW Forever

Sorted. Bag Addon (by Daft Vader / CraftyFoxDigital) packaged for WoW: Forever, so WowUp installs it on a Forever installation.

Sorted has no public source repository. The first commit imports v2.4.5 exactly as published on [CurseForge](https://www.curseforge.com/wow/addons/sorted); every change after it is a Forever fix.

## Controller support

In controller mode (Forever's gamepad UI) Sorted's windows work with the pad:

- **D-pad**: moves the cursor over items and buttons. The list scrolls as the cursor reaches its top or bottom edge, and left/right stay within a row.
- **A**: picks up / places an item.
- **X**: uses / equips / opens / sells the item under the cursor. It goes through the game's secure item button, so protected items such as the Hearthstone are never blocked.
- **Y**: opens the item menu (Bind to Action Bar, Destroy, Share in Chat, Split Stack). On a column heading, it opens the grouping and columns menu.
- **B**: closes the window, or puts a held item back.
- **LB / RB**: step between the side tabs (bank, guild bank, warband, currency), the column headings, the items and the category buttons.
- **Right stick**: scrolls the item list fast.
- **LT / RT**: switch windows.

The window with the controller's focus glows as the game's own windows do, and the gamepad UI's bags button opens and closes Sorted. See `Sorted/Gamepad.lua`.

Limitations:

- **List view only.** Grid view is not supported with the controller.
- **Not in combat.** When combat starts, the controller goes back to the game (the windows stay usable with the mouse); use the game's own bags during a fight. Addons can't change bindings or move the controller cursor in combat.
- **Bind to Action Bar** starts the game's own action bar editor. Started from an addon, it can leave the game showing "Sorted tried to call the protected function SetPreferredGamepadInteractTarget" later (around the radial menu or the action bar); a `/reload` clears it.
