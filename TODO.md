# TODO

## 1. Import the BiS lists dynamically - DONE (/lc_bis_sync, weekly: WoWSims for 24 specs, Wowhead for 7)
Right now `addon/LootCouncilForever/BiS.lua` is built once from WoWSims Phase 1 screenshots.
Idea: the bot downloads the WoWSims Forever gear sets (github.com/wowsims/forever) on a schedule
or with a Discord command, and writes `BiS.lua` into the addon folder, the same way it writes
`ParseData.lua`. The master looter's own picks (BiS by spec tab) stay on top of it.

## 2. Show stat changes in the roll window - DONE ("Stat change if equipped" column)
When people roll on an item, show next to their equipped item what they gain or lose with the
new one, e.g. `+12 Agility  -8 Stamina  +1% Crit`, compared with what they wear in that slot.
