# RaidBot + Loot Council Forever

- `bot/` - the Discord bot (Raid-Helper channel renaming, Loot Council list, Warcraft Logs parse sync).
  Copy `.env.example` to `.env`, fill it in, `pip install -r requirements.txt`, run with `RaidBot Control.pyw`.
- `addon/LootCouncilForever/` - the WoW Forever addon. Copy the folder to
  `World of Warcraft\_forever_\Interface\AddOns\`.

`.env` holds the Discord token and Warcraft Logs secret and is never committed (see `.gitignore`).
