# Raid-Helper Channel Renamer

Renames a channel to the title of the newest Raid-Helper event posted in it.

## Setup

1. **Create the bot** at https://discord.com/developers/applications
   → New Application → *Bot* → Reset Token (copy it).
   Under *Privileged Gateway Intents* turn on **Message Content Intent**.
2. **Invite it**: *OAuth2 → URL Generator* → scopes `bot` + `applications.commands`,
   permissions **View Channels**, **Read Message History**, **Manage Channels**.
3. **Install & run** (Python 3.10+):
   ```
   pip install -r requirements.txt
   cp .env.example .env      # then edit .env
   python bot.py
   ```
   To get a channel ID: Discord Settings → Advanced → Developer Mode, then right-click the channel → Copy Channel ID.

## How it works

- When Raid-Helper posts or edits an event in a watched channel, the bot renames the channel.
- `/rename_now` – rename from the latest event right away.
- `/preview` – see which title it would pick (try this first).

## Notes

- Discord only allows **2 renames per channel per 10 minutes**. Extra renames get queued and applied when allowed.
- Text channel names are always lowercase with dashes (Discord's rule), e.g.
  `Molten Core Saturday` → `molten-core-saturday`. Voice channels can keep spaces if you set `SLUGIFY=false`.
- If `/preview` finds nothing, your server may use a custom Raid-Helper bot: right-click it → Copy User ID and set `RAID_HELPER_ID` in `.env`.
