"""
Raid-Helper channel renamer.

Watches one or more channels. Whenever Raid-Helper posts (or edits) an event
there, the bot renames the channel to that event's title.

Commands (slash):
  /rename_now   - rename this channel from the newest Raid-Helper event right now
  /preview      - show which title the bot would use, without renaming
"""

import asyncio
import json
import os
from pathlib import Path
from urllib.parse import unquote_plus
import re
import socket
import sys
import time
import atexit

BASE = Path(__file__).resolve().parent

# Started with pythonw (no window): write everything to bot.log instead
if sys.stdout is None or sys.stderr is None:
    _logfile = BASE / "bot.log"
    if _logfile.exists() and _logfile.stat().st_size > 1_000_000:
        _logfile.replace(BASE / "bot.log.old")
    _log = open(_logfile, "a", encoding="utf-8", buffering=1)
    sys.stdout = sys.stdout or _log
    sys.stderr = sys.stderr or _log

# Only one copy of the bot may run at a time
_lock = socket.socket()
try:
    _lock.bind(("127.0.0.1", 47831))
except OSError:
    print("RaidBot is already running - exiting.")
    sys.exit(0)

# Remember our process ID so "Stop RaidBot.bat" can stop us
_pidfile = BASE / "bot.pid"
_pidfile.write_text(str(os.getpid()))
atexit.register(lambda: _pidfile.unlink(missing_ok=True))

import aiohttp
import discord
from discord import app_commands
from dotenv import load_dotenv

load_dotenv(BASE / ".env")

TOKEN = os.environ["DISCORD_TOKEN"]

# Comma-separated channel IDs to watch. Leave empty to watch every channel
# the bot can see.
WATCH_CHANNELS = {
    int(c) for c in os.getenv("WATCH_CHANNEL_IDS", "").replace(" ", "").split(",") if c
}

# Raid-Helper's bot user ID. Override in .env if your server uses a different
# Raid-Helper instance (e.g. a premium/custom bot).
RAID_HELPER_ID = int(os.getenv("RAID_HELPER_ID", "579155972115660803"))

# Optional text placed in front of the name, e.g. "📅-"
PREFIX = os.getenv("NAME_PREFIX", "")

# Text channels: lowercase-with-dashes (Discord does this anyway).
# Set to "false" to keep spaces/capitals (only works for voice/forum/stage).
SLUGIFY = os.getenv("SLUGIFY", "true").lower() == "true"

# Add the event date to the name, e.g. "onyxia-21-12-2026-sign-up" (default: no date)
# The event's date goes in the channel name (from the newest Raid-Helper event).
# Turn it off with SHOW_DATE=false in .env (the old INCLUDE_DATE setting isn't used any more).
INCLUDE_DATE = os.getenv("SHOW_DATE", "true").lower() == "true"

# Text added after the name, e.g. "onyxia-21-12-2026-sign-up"
SUFFIX = os.getenv("NAME_SUFFIX", " sign-up")

# How many recent messages to scan when looking for the latest event.
HISTORY_LIMIT = int(os.getenv("HISTORY_LIMIT", "50"))

# Discord only allows 2 renames per channel every 10 minutes.
RENAME_WINDOW = 600
RENAMES_PER_WINDOW = 2

intents = discord.Intents.default()
intents.message_content = True  # needed to read Raid-Helper's embeds

client = discord.Client(intents=intents)
tree = app_commands.CommandTree(client)

_rename_log: dict[int, list[float]] = {}   # channel_id -> timestamps
_pending: dict[int, asyncio.Task] = {}     # channel_id -> delayed rename


# ---------------------------------------------------------------- parsing ---

MD_LINK = re.compile(r"\[([^\]]+)\]\([^)]+\)")
CUSTOM_EMOJI = re.compile(r"<a?:\w+:\d+>")
DISCORD_TIMESTAMP = re.compile(r"<t:\d+(:\w)?>")
MARKDOWN = re.compile(r"[*_~`>|#]")


def clean(text: str) -> str:
    text = MD_LINK.sub(r"\1", text)
    text = CUSTOM_EMOJI.sub("", text)
    text = DISCORD_TIMESTAMP.sub("", text)
    text = MARKDOWN.sub("", text)
    return " ".join(text.split()).strip()


def _is_rh_author(author: dict) -> bool:
    if int(author.get("id", 0)) == RAID_HELPER_ID:
        return True
    names = (author.get("username") or "") + (author.get("global_name") or "")
    names = names.lower().replace(" ", "").replace("-", "")
    return bool(author.get("bot")) and "raidhelper" in names


def is_raid_helper(message: discord.Message) -> bool:
    return _is_rh_author({"id": message.author.id, "username": message.author.name,
                          "global_name": message.author.global_name or "",
                          "bot": message.author.bot})


def _component_texts(components: list) -> list[str]:
    """Collect text from new-style (Components V2) messages, in order."""
    out = []
    for c in components or []:
        if c.get("type") == 10 and c.get("content"):        # Text Display
            out.append(c["content"])
        for key in ("components",):
            out += _component_texts(c.get(key, []))
        if isinstance(c.get("accessory"), dict):
            out += _component_texts([c["accessory"]])
    return out


def _first_good_line(texts: list[str]) -> str | None:
    for t in texts:
        for line in (t or "").split("\n"):
            line = clean(line)
            if len(line) >= 2:
                return line
    return None


GCAL_TEXT = re.compile(r"google\.com/calendar/event\?(?:[^)\s]*?&)?text=([^&)\s]+)")
# Dates like 21/12/2026, 24-12-2026, 21.12.26 and times like 20:00, anywhere in the name
DATE_TIME = re.compile(r"\b\d{1,2}[/.\-]\d{1,2}(?:[/.\-]\d{2,4})?\b|\b\d{1,2}:\d{2}\b")
EMOJI_CHAR = re.compile(r"<a?:(\w+):\d+>")


def _title_from_gcal(e: dict) -> str | None:
    """Raid-Helper's 'Gcal' link carries the event name: text=Onyxia%2021/12/2026"""
    blob = (e.get("description") or "") + "".join((f.get("value") or "") for f in (e.get("fields") or []))
    m = GCAL_TEXT.search(blob)
    if not m:
        return None
    text = unquote_plus(m.group(1))
    if not INCLUDE_DATE:
        text = DATE_TIME.sub(" ", text)
    return clean(text) or None


def _title_from_letter_emojis(e: dict) -> str | None:
    """The first line spells the name with letter emojis: <:O:..><:N:..>..."""
    first = (e.get("description") or "").split("\n", 1)[0]
    names = EMOJI_CHAR.findall(first)
    if len(names) < 2:
        return None
    text = "".join(n if len(n) == 1 else " " for n in names)
    words = text.split()
    if not INCLUDE_DATE:
        words = [w for w in words if not w.isdigit()]
    return " ".join(words).title() or None


def _is_signup_post(m: dict) -> bool:
    """Real Raid-Helper events have sign-up buttons (custom_id 'event-...')."""
    def walk(cs):
        for c in cs or []:
            if str(c.get("custom_id", "")).startswith(("event-", "signupsettings-")):
                return True
            if walk(c.get("components")):
                return True
        return False
    return walk(m.get("components"))


# Raid-Helper writes the event time as a Discord timestamp: <t:1767035400:F>
DISCORD_TS = re.compile(r"<t:(\d{9,11})(?::[a-zA-Z])?>")
DATE_FORMAT = os.getenv("DATE_FORMAT", "%d-%m")       # day-month, no year


def _event_date(m: dict) -> str | None:
    """The event's date from the first Discord timestamp in the Raid-Helper post."""
    texts = [m.get("content") or ""]
    for e in m.get("embeds", []):
        texts += [e.get("title") or "", e.get("description") or ""]
        texts += [(f.get("name") or "") + " " + (f.get("value") or "") for f in (e.get("fields") or [])]
    texts += _component_texts(m.get("components", []))
    for t in texts:
        hit = DISCORD_TS.search(t or "")
        if hit:
            return time.strftime(DATE_FORMAT, time.localtime(int(hit.group(1))))
    return None


def raw_event_title(m: dict) -> str | None:
    """Pull the event title out of a raw Raid-Helper message (Discord JSON)."""
    title = _raw_event_name(m)
    if not title or not INCLUDE_DATE:
        return title
    # the date from the event time; if there is none, the date written in the name (no year)
    when = _event_date(m)
    written = re.search(r"\b(\d{1,2})[/.\-](\d{1,2})(?:[/.\-]\d{2,4})?\b", title)
    name = clean(DATE_TIME.sub(" ", title)) or title
    if not when and written:
        when = f"{int(written.group(1)):02d}-{int(written.group(2)):02d}"
    if when:
        return f"{name} {when}"
    print("  (no date found in the Raid-Helper post)")
    return name


def _raw_event_name(m: dict) -> str | None:
    if not _is_rh_author(m.get("author", {})):
        return None
    if not _is_signup_post(m):
        return None   # skip reminders/announcements, only real events count
    for e in m.get("embeds", []):
        t = _title_from_gcal(e) or _title_from_letter_emojis(e)
        if t:
            return t
    for e in m.get("embeds", []):
        t = _first_good_line([e.get("title"), (e.get("author") or {}).get("name"),
                              e.get("description")])
        if t:
            return t
    t = _first_good_line(_component_texts(m.get("components", [])))
    if t:
        return t
    return _first_good_line([m.get("content")])


# Small-caps letters, e.g. "onyxia-sign-up" -> "ᴏɴʏxɪᴀ-ꜱɪɢɴ-ᴜᴘ" (turn off with SMALL_CAPS=false)
SMALL_CAPS = os.getenv("SMALL_CAPS", "true").lower() == "true"
_SMALL = str.maketrans("abcdefghijklmnopqrstuvwxyz", "ᴀʙᴄᴅᴇꜰɢʜɪᴊᴋʟᴍɴᴏᴘǫʀꜱᴛᴜᴠᴡxʏᴢ")


def to_channel_name(title: str) -> str:
    name = PREFIX + title + SUFFIX
    if SLUGIFY:
        name = name.lower()
        name = re.sub(r"[^\w\-]+", "-", name)  # \w keeps letters of any language
        name = re.sub(r"-{2,}", "-", name).strip("-")
    name = name[:100] or "event"
    if SMALL_CAPS:
        name = name.lower().translate(_SMALL)
    return name


DEBUG_FILE = Path(__file__).with_name("debug_messages.json")


async def latest_event(channel) -> str | None:
    print(f"[scan] Looking through #{channel} ...")
    raw = await client.http.logs_from(channel.id, HISTORY_LIMIT)
    print(f"  read {len(raw)} messages")
    for m in raw:
        a = m.get("author", {})
        if a.get("bot"):
            print(f"  bot message from {a.get('username')} (id {a.get('id')}), "
                  f"embeds={len(m.get('embeds', []))}, components={len(m.get('components', []))}")
        title = raw_event_title(m)
        if title:
            print(f"  -> using: {title}")
            return title
    print("  -> no Raid-Helper event found")
    # Save the bot messages so they can be checked when no event is found
    try:
        bots = [m for m in raw if m.get("author", {}).get("bot")]
        DEBUG_FILE.write_text(json.dumps(bots, indent=2, ensure_ascii=False), encoding="utf-8")
        print(f"  saved {len(bots)} bot messages to {DEBUG_FILE.name}")
    except Exception as e:
        print("  could not write debug file:", e)
    return None


# --------------------------------------------------------------- renaming ---

def _slots_used(channel_id: int) -> list[float]:
    now = time.monotonic()
    log = [t for t in _rename_log.get(channel_id, []) if now - t < RENAME_WINDOW]
    _rename_log[channel_id] = log
    return log


async def rename(channel: discord.abc.GuildChannel, title: str) -> str:
    new_name = to_channel_name(title)
    if channel.name == new_name:
        return f"Already named `{new_name}`."

    log = _slots_used(channel.id)
    if len(log) >= RENAMES_PER_WINDOW:
        wait = RENAME_WINDOW - (time.monotonic() - log[0]) + 2
        # Replace any queued rename with the newest title
        if channel.id in _pending:
            _pending[channel.id].cancel()

        async def later():
            await asyncio.sleep(wait)
            _pending.pop(channel.id, None)
            await rename(channel, title)

        _pending[channel.id] = asyncio.create_task(later())
        return f"Discord rate limit hit - will rename to `{new_name}` in ~{int(wait // 60) + 1} min."

    old = channel.name
    await channel.edit(name=new_name, reason="Latest Raid-Helper event")
    log.append(time.monotonic())
    print(f"[rename] #{old} -> #{new_name}")
    return f"Renamed `{old}` → `{new_name}`."


WATCH_FILE = Path(__file__).with_name("watched_channels.json")


def load_watched() -> set[int]:
    """Channels from /watch are saved in watched_channels.json.
    The first time, it starts with the IDs from .env."""
    try:
        return {int(c) for c in json.loads(WATCH_FILE.read_text(encoding="utf-8"))}
    except FileNotFoundError:
        return set(WATCH_CHANNELS)
    except Exception as e:
        print("[warn] Could not read", WATCH_FILE.name, e)
        return set(WATCH_CHANNELS)


def save_watched():
    WATCH_FILE.write_text(json.dumps(sorted(WATCHED)), encoding="utf-8")


WATCHED = load_watched()
save_watched()


def watched(channel) -> bool:
    return channel.id in WATCHED


# ----------------------------------------------------------------- events ---

async def sync_guild(guild: discord.Guild):
    try:
        tree.copy_global_to(guild=guild)
        cmds = await tree.sync(guild=guild)
        print(f"[commands] {len(cmds)} commands ready on '{guild.name}'")
    except Exception as e:
        print(f"[error] could not add commands on '{guild.name}':", repr(e))


@client.event
async def on_guild_join(guild: discord.Guild):
    print(f"[join] Added to server '{guild.name}'")
    await sync_guild(guild)


@tree.error
async def on_app_command_error(interaction: discord.Interaction, error):
    print("[error] command failed:", repr(error))
    text = f"Something went wrong: `{error}`"
    if interaction.response.is_done():
        await interaction.followup.send(text, ephemeral=True)
    else:
        await interaction.response.send_message(text, ephemeral=True)

@client.event
async def on_ready():
    # Register commands on each server directly - they show up instantly
    for g in client.guilds:
        await sync_guild(g)
    try:   # remove the old global copies so commands aren't listed twice
        await client.http.bulk_upsert_global_commands(client.application_id, [])
    except Exception as e:
        print("[warn] could not clear global commands:", e)
    print(f"Logged in as {client.user} - watching "
          f"{len(WATCHED)} channel(s)")
    start_wcl_sync()
    start_bis_sync()
    # Catch up on events posted while the bot was offline
    for cid in list(WATCHED):
        channel = client.get_channel(cid)
        if channel is None:
            print(f"[warn] Can't see channel {cid} - check the bot's View Channel permission")
        else:
            schedule_scan(channel)


_scan_tasks: dict[int, asyncio.Task] = {}


def schedule_scan(channel):
    """Raid-Helper posts, then edits a few times - wait a moment, then check once."""
    if channel is None or getattr(channel, "guild", None) is None or not watched(channel):
        return
    if channel.id in _scan_tasks:
        _scan_tasks[channel.id].cancel()

    async def run():
        await asyncio.sleep(5)
        _scan_tasks.pop(channel.id, None)
        try:
            title = await latest_event(channel)
            if title:
                print("[event]", title, "->", await rename(channel, title))
        except discord.Forbidden:
            print(f"[error] Missing permissions in #{channel}")
        except Exception as e:
            print("[error]", repr(e))

    _scan_tasks[channel.id] = asyncio.create_task(run())


@client.event
async def on_message(message: discord.Message):
    if is_raid_helper(message):
        schedule_scan(message.channel)


@client.event
async def on_raw_message_edit(payload: discord.RawMessageUpdateEvent):
    if _is_rh_author(payload.data.get("author", {})):
        schedule_scan(client.get_channel(payload.channel_id))


# --------------------------------------------------------------- commands ---

@tree.command(name="rename_now", description="Rename this channel to the latest Raid-Helper event")
@app_commands.default_permissions(manage_channels=True)
async def rename_now(interaction: discord.Interaction):
    await interaction.response.defer(ephemeral=True)
    title = await latest_event(interaction.channel)
    if not title:
        await interaction.followup.send("No Raid-Helper event found in the last "
                                        f"{HISTORY_LIMIT} messages.")
        return
    try:
        await interaction.followup.send(await rename(interaction.channel, title))
    except discord.Forbidden:
        await interaction.followup.send("I need the **Manage Channels** permission here.")
    except Exception as e:
        print("[error]", repr(e))
        await interaction.followup.send(f"Error: `{e}`")


@tree.command(name="preview", description="Show which event title would be used")
async def preview(interaction: discord.Interaction):
    await interaction.response.defer(ephemeral=True)
    title = await latest_event(interaction.channel)
    if title:
        await interaction.followup.send(f"Event: **{title}**\nChannel name: `{to_channel_name(title)}`")
    else:
        await interaction.followup.send("No Raid-Helper event found.")


@tree.command(name="watch", description="Auto-rename this channel from Raid-Helper events")
@app_commands.default_permissions(manage_channels=True)
@app_commands.guild_only()
async def watch(interaction: discord.Interaction):
    ch = interaction.channel
    if ch.id in WATCHED:
        await interaction.response.send_message("I'm already watching this channel.", ephemeral=True)
        return
    perms = ch.permissions_for(interaction.guild.me)
    missing = [n for n, ok in [("View Channel", perms.view_channel),
                               ("Read Message History", perms.read_message_history),
                               ("Manage Channels", perms.manage_channels)] if not ok]
    WATCHED.add(ch.id)
    save_watched()
    msg = "Watching this channel. I'll rename it whenever Raid-Helper posts an event."
    if missing:
        msg += "\n⚠️ I'm missing: **" + ", ".join(missing) + "** here - please add them."
    await interaction.response.send_message(msg, ephemeral=True)
    schedule_scan(ch)


@tree.command(name="unwatch", description="Stop auto-renaming this channel")
@app_commands.default_permissions(manage_channels=True)
@app_commands.guild_only()
async def unwatch(interaction: discord.Interaction):
    if interaction.channel.id in WATCHED:
        WATCHED.discard(interaction.channel.id)
        save_watched()
        await interaction.response.send_message("Stopped watching this channel.", ephemeral=True)
    else:
        await interaction.response.send_message("I wasn't watching this channel.", ephemeral=True)


@tree.command(name="watchlist", description="Show the channels on this server that I rename")
@app_commands.default_permissions(manage_channels=True)
@app_commands.guild_only()
async def watchlist(interaction: discord.Interaction):
    here = [c.mention for c in interaction.guild.channels if c.id in WATCHED]
    await interaction.response.send_message(
        "Watching: " + (", ".join(here) if here else "no channels on this server yet. Use /watch."),
        ephemeral=True)


# ------------------------------------------------------------ sign-up gate ---
# Click 🫡 on a post (e.g. in #raid-info) -> get a role. Remove it -> lose the role.

GATE_FILE = BASE / "gate.json"
MSG_LINK = re.compile(r"discord(?:app)?\.com/channels/(\d+)/(\d+)/(\d+)")


def _load_gates() -> dict:
    try:
        return json.loads(GATE_FILE.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except Exception as e:
        print("[warn] could not read gate.json:", e)
        return {}


GATES = _load_gates()


def _save_gates():
    GATE_FILE.write_text(json.dumps(GATES, indent=2, ensure_ascii=False), encoding="utf-8")


def _norm(emoji) -> str:
    return str(emoji).replace("\ufe0f", "").strip()


async def _set_role(guild_id: int, user_id: int, role_id: int, give: bool) -> bool:
    try:
        if give:
            await client.http.add_role(guild_id, user_id, role_id, reason="Clicked the raid-info emoji")
        else:
            await client.http.remove_role(guild_id, user_id, role_id, reason="Removed the raid-info emoji")
        return True
    except discord.Forbidden:
        print("[gate] Can't change roles: I need Manage Roles, and my role must be ABOVE the role I give")
    except discord.HTTPException as e:
        print("[gate] error:", e)
    return False


async def _on_reaction(payload: discord.RawReactionActionEvent, give: bool):
    g = GATES.get(str(payload.guild_id))
    if not g or payload.message_id != g["message_id"] or _norm(payload.emoji) != g["emoji"]:
        return
    if payload.user_id == client.user.id or (payload.member and payload.member.bot):
        return
    if await _set_role(payload.guild_id, payload.user_id, g["role_id"], give):
        print(f"[gate] {'gave' if give else 'removed'} role for user {payload.user_id}")


@client.event
async def on_raw_reaction_add(payload: discord.RawReactionActionEvent):
    await _on_reaction(payload, True)


@client.event
async def on_raw_reaction_remove(payload: discord.RawReactionActionEvent):
    await _on_reaction(payload, False)


@tree.command(name="gate_setup", description="Give a role to everyone who clicks an emoji on a post")
@app_commands.describe(message_link="Right-click the post > Copy Message Link",
                       role="The role people get (e.g. Raider)",
                       emoji="The emoji to click (default 🫡)")
@app_commands.default_permissions(manage_roles=True)
@app_commands.guild_only()
async def gate_setup(interaction: discord.Interaction, message_link: str, role: discord.Role,
                     emoji: str = "🫡"):
    await interaction.response.defer(ephemeral=True)
    guild = interaction.guild
    m = MSG_LINK.search(message_link)
    if not m or int(m.group(1)) != guild.id:
        await interaction.followup.send("That isn't a message link from this server. "
                                        "Right-click the post > **Copy Message Link**.")
        return
    channel_id, message_id = int(m.group(2)), int(m.group(3))
    me = guild.me

    problems = []
    if role.is_default() or role.managed:
        await interaction.followup.send("Pick a normal role (not @everyone or a bot's own role).")
        return
    if not me.guild_permissions.manage_roles:
        problems.append("I need the **Manage Roles** permission (Server Settings > Roles > my role).")
    if role >= me.top_role:
        problems.append(f"In **Server Settings > Roles**, drag my role **above** {role.mention}.")

    try:
        channel = guild.get_channel(channel_id) or await guild.fetch_channel(channel_id)
        msg = await channel.fetch_message(message_id)
    except discord.HTTPException:
        await interaction.followup.send("I can't read that post. Give me **View Channel** and "
                                        "**Read Message History** in that channel, then try again.")
        return

    GATES[str(guild.id)] = {"channel_id": channel_id, "message_id": message_id,
                            "role_id": role.id, "emoji": _norm(emoji)}
    _save_gates()

    try:
        await msg.add_reaction(emoji)
    except discord.HTTPException:
        problems.append(f"I couldn't add {emoji} to the post myself (I need **Add Reactions** there) "
                        f"- please add it yourself.")

    # People who already clicked before the setup get the role too
    given = 0
    if me.guild_permissions.manage_roles and role < me.top_role:
        for r in msg.reactions:
            if _norm(r.emoji) == _norm(emoji):
                async for user in r.users():
                    if not user.bot and await _set_role(guild.id, user.id, role.id, True):
                        given += 1

    text = (f"Done. Everyone who clicks {emoji} on [that post]({msg.jump_url}) gets {role.mention}, "
            f"and loses it if they remove the {emoji}.")
    if given:
        text += f"\nGave {role.mention} to **{given}** people who had already clicked."
    if problems:
        text += "\n\n⚠️ Fix this first:\n- " + "\n- ".join(problems)
    await interaction.followup.send(text)


@tree.command(name="gate_off", description="Stop giving the role for the emoji")
@app_commands.default_permissions(manage_roles=True)
@app_commands.guild_only()
async def gate_off(interaction: discord.Interaction):
    if GATES.pop(str(interaction.guild.id), None):
        _save_gates()
        await interaction.response.send_message(
            "Turned off. People keep the role they already have.", ephemeral=True)
    else:
        await interaction.response.send_message("It wasn't set up on this server.", ephemeral=True)


# --------------------------------------------------- loot council list ---
# Reads the WoW addon "Loot Council Forever" saved file and posts the LC items.

WOW_DIR = Path(os.getenv("WOW_FOREVER_DIR", r"C:\Program Files (x86)\World of Warcraft\_forever_"))
LC_RAID_ORDER = ["Barrow Deeps", "Hyjal Summit", "Onyxia's Lair"]


class _LuaReader:
    """Small reader for WoW SavedVariables files (plain Lua tables)."""

    def __init__(self, text: str):
        self.s, self.i = text, 0

    def err(self, msg):
        raise ValueError(f"{msg} at position {self.i}")

    def ws(self):
        s = self.s
        while self.i < len(s):
            c = s[self.i]
            if c in " \t\r\n,;":
                self.i += 1
            elif s.startswith("--[[", self.i):
                end = s.find("]]", self.i)
                self.i = len(s) if end < 0 else end + 2
            elif s.startswith("--", self.i):
                end = s.find("\n", self.i)
                self.i = len(s) if end < 0 else end + 1
            else:
                break

    def eof(self):
        self.ws()
        return self.i >= len(self.s)

    def ident(self):
        m = re.compile(r"[A-Za-z_]\w*").match(self.s, self.i)
        if not m:
            self.err("expected a name")
        self.i = m.end()
        return m.group()

    def string(self):
        q = self.s[self.i]
        self.i += 1
        out = []
        while self.i < len(self.s):
            c = self.s[self.i]
            if c == q:
                self.i += 1
                return "".join(out)
            if c == "\\":
                self.i += 1
                e = self.s[self.i]
                if e.isdigit():
                    m = re.compile(r"\d{1,3}").match(self.s, self.i)
                    out.append(chr(int(m.group())))
                    self.i = m.end()
                    continue
                out.append({"n": "\n", "t": "\t", "r": "\r", "\n": "\n"}.get(e, e))
                self.i += 1
                continue
            out.append(c)
            self.i += 1
        self.err("unfinished string")

    def value(self):
        self.ws()
        s, i = self.s, self.i
        c = s[i]
        if c in "\"'":
            return self.string()
        if c == "{":
            return self.table()
        m = re.compile(r"-?(0x[0-9a-fA-F]+|\d+\.?\d*(e[-+]?\d+)?|\.\d+)").match(s, i)
        if m:
            self.i = m.end()
            t = m.group()
            return int(t, 16) if "x" in t.lower() else (float(t) if any(ch in t for ch in ".eE") else int(t))
        word = self.ident()
        if word in ("true", "false"):
            return word == "true"
        if word == "nil":
            return None
        self.err(f"unexpected '{word}'")

    def table(self):
        self.i += 1  # {
        out, n = {}, 1
        while True:
            self.ws()
            if self.s[self.i] == "}":
                self.i += 1
                return out
            if self.s[self.i] == "[":
                self.i += 1
                key = self.value()
                self.ws()
                if self.s[self.i] != "]":
                    self.err("expected ]")
                self.i += 1
                self.ws()
                if self.s[self.i] != "=":
                    self.err("expected =")
                self.i += 1
                out[key] = self.value()
                continue
            m = re.compile(r"([A-Za-z_]\w*)\s*=(?!=)").match(self.s, self.i)
            if m:
                self.i = m.end()
                out[m.group(1)] = self.value()
                continue
            out[n] = self.value()
            n += 1


def read_saved_variables(path: Path) -> dict:
    r = _LuaReader(path.read_text(encoding="utf-8", errors="replace"))
    out = {}
    while not r.eof():
        name = r.ident()
        r.ws()
        if r.s[r.i] != "=":
            r.err("expected =")
        r.i += 1
        out[name] = r.value()
    return out


def find_lc_file() -> Path | None:
    custom = os.getenv("LC_SAVEDVARS")
    if custom:
        p = Path(custom)
        return p if p.exists() else None
    files = list(WOW_DIR.glob("WTF/Account/*/SavedVariables/LootCouncilForever.lua"))
    return max(files, key=lambda f: f.stat().st_mtime) if files else None


def _item_name(it: dict, item_id) -> str:
    name = it.get("name")
    if not name and it.get("link"):
        m = re.search(r"\[(.+?)\]", it["link"])
        name = m.group(1) if m else None
    return name or f"Item {item_id}"


def build_lc_embeds() -> tuple[list[discord.Embed], str | None]:
    path = find_lc_file()
    if not path:
        return [], ("I can't find the addon's saved file. In WoW, mark some items and type **/reload**, "
                    f"then try again.\n(I'm looking in `{WOW_DIR}\\WTF\\Account\\...\\SavedVariables`.)")
    try:
        db = read_saved_variables(path).get("LootCouncilForeverDB") or {}
    except Exception as e:
        return [], f"I couldn't read the addon's saved file: `{e}`"

    groups: dict[str, list[tuple[str, str]]] = {}
    for item_id, it in (db.get("items") or {}).items():
        if isinstance(it, dict) and it.get("lc"):
            raid = it.get("raid") or "Other"
            groups.setdefault(raid, []).append((it.get("boss") or "", _item_name(it, item_id)))
    if not groups:
        return [], "No items are marked as Loot Council yet. Mark some in the addon (`/lc`), then type **/reload**."

    saved = time.strftime("%d/%m/%Y %H:%M", time.localtime(path.stat().st_mtime))
    order = LC_RAID_ORDER + sorted(r for r in groups if r not in LC_RAID_ORDER)
    total = sum(len(v) for v in groups.values())

    embeds, current, size = [], None, 0

    def new_embed():
        e = discord.Embed(title="Loot Council items" if not embeds else "Loot Council items (cont.)",
                          color=0xFF8000)
        e.set_footer(text=f"{total} items - from the addon, saved {saved}")
        embeds.append(e)
        return e

    for raid in order:
        if raid not in groups:
            continue
        lines = []
        for boss, name in sorted(groups[raid]):
            lines.append(f"• **{name}**" + (f" - {boss}" if boss else ""))
        chunk, chunks = "", []
        for line in lines:
            if len(chunk) + len(line) + 1 > 1000:
                chunks.append(chunk)
                chunk = ""
            chunk += line + "\n"
        chunks.append(chunk)
        for n, text in enumerate(chunks):
            field_name = raid if n == 0 else f"{raid} (cont.)"
            if current is None or len(current.fields) >= 25 or size + len(text) + len(field_name) > 5500:
                current, size = new_embed(), 0
            current.add_field(name=field_name, value=text, inline=False)
            size += len(text) + len(field_name)
    return embeds[:10], None


@tree.command(name="post_lc_list", description="Show the Loot Council item list (only you can see it)")
async def post_lc_list(interaction: discord.Interaction):
    embeds, problem = build_lc_embeds()
    if problem:
        await interaction.response.send_message(problem, ephemeral=True)
    else:
        await interaction.response.send_message(embeds=embeds, ephemeral=True)


@tree.command(name="post_lc_list_print", description="Post the Loot Council item list in this channel for everyone")
@app_commands.default_permissions(manage_messages=True)
@app_commands.guild_only()
async def post_lc_list_print(interaction: discord.Interaction):
    if not interaction.user.guild_permissions.manage_messages:
        await interaction.response.send_message("Only moderators can post the list. Use `/post_lc_list` to see it yourself.",
                                                ephemeral=True)
        return
    embeds, problem = build_lc_embeds()
    if problem:
        await interaction.response.send_message(problem, ephemeral=True)
    else:
        await interaction.response.send_message(embeds=embeds)


# ------------------------------------------------- warcraft logs parses ---
# Downloads the guild's parses from Warcraft Logs and saves them into the WoW
# addon folder (ParseData.lua). The addon reads that file on /reload.

WCL_BASE = os.getenv("WCL_BASE", "https://forever.warcraftlogs.com").rstrip("/")
WCL_CLIENT_ID = os.getenv("WCL_CLIENT_ID", "").strip()
WCL_CLIENT_SECRET = os.getenv("WCL_CLIENT_SECRET", "").strip()
WCL_GUILD_ID = int(os.getenv("WCL_GUILD_ID", "839630"))
# Automatic sync once a week, on this PC's clock (Greece time): Wednesday 16:00.
# Mon=0 Tue=1 Wed=2 Thu=3 Fri=4 Sat=5 Sun=6. Use /lc_sync in Discord for an extra sync.
WCL_SYNC_DAY = int(os.getenv("WCL_SYNC_DAY", "2"))
WCL_SYNC_TIME = os.getenv("WCL_SYNC_TIME", "16:00")
WCL_TODAY_MINUTES = 25        # reuse a player's Today number for this long
WCL_HIST_HOURS = 6            # reuse a player's Historical number for this long
WCL_CACHE_FILE = BASE / "wcl_cache.json"   # keeps numbers across bot restarts
WCL_RAID = os.getenv("WCL_RAID", "Hyjal Summit")   # only this raid's parses are shown
PARSE_FILE = WOW_DIR / "Interface" / "AddOns" / "LootCouncilForever" / "ParseData.lua"


class WarcraftLogs:
    def __init__(self):
        self.route = None
        self.last_status = "not synced yet"

    def configured(self) -> bool:
        return bool(WCL_CLIENT_ID and WCL_CLIENT_SECRET)

    # Forever's own site has the login but (for now) answers queries on the www API.
    # Try these in order and keep the first one that works.
    ROUTES = [
        (WCL_BASE, WCL_BASE),                                # (API host, login host)
        ("https://www.warcraftlogs.com", WCL_BASE),
        ("https://www.warcraftlogs.com", "https://www.warcraftlogs.com"),
    ]

    async def _get_token(self, session, host: str):
        tokens = self.__dict__.setdefault("tokens", {})
        tok = tokens.get(host)
        if tok and time.time() < tok[1] - 60:
            return tok[0]
        auth = aiohttp.BasicAuth(WCL_CLIENT_ID, WCL_CLIENT_SECRET)
        async with session.post(f"{host}/oauth/token", data={"grant_type": "client_credentials"},
                                auth=auth) as r:
            if r.status != 200:
                raise RuntimeError(f"Warcraft Logs login failed ({r.status}) - check WCL_CLIENT_ID / WCL_CLIENT_SECRET")
            data = await r.json()
        tokens[host] = (data["access_token"], time.time() + float(data.get("expires_in", 3600)))
        return data["access_token"]

    async def _post(self, session, route, query, variables):
        api, login = route
        token = await self._get_token(session, login)
        async with session.post(f"{api}/api/v2/client", json={"query": query, "variables": variables or {}},
                                headers={"Authorization": f"Bearer {token}"}) as r:
            text = await r.text()
            if r.status != 200:
                return r.status, text
            return 200, json.loads(text)

    async def gql(self, session, query: str, variables: dict | None = None) -> dict:
        if getattr(self, "route", None):
            # the working address first; the others as a backup if it refuses
            routes = [self.route] + [r for r in self.ROUTES if r != self.route]
        else:
            routes = self.ROUTES
        problems = []
        for route in routes:
            status, data = await self._post(session, route, query, variables)
            if status != 200:
                hint = ""
                if "opted into" in str(data):
                    hint = " (Warcraft Logs says the key must be opted into their new API rate limits - see your API client page)"
                problems.append(f"{route[0]} -> {status}{hint}")
                continue
            if data.get("errors"):
                msg = "; ".join(e.get("message", "?") for e in data["errors"])[:300]
                # a wrong host often just doesn't know the guild/report: try the next one
                if not getattr(self, "route", None) and ("not exist" in msg.lower() or "no guild" in msg.lower()):
                    problems.append(f"{route[0]} -> {msg}")
                    continue
                if "points" in msg.lower():
                    # one Warcraft Logs server can run out of its "database points" while
                    # another still answers - try the next address before giving up
                    first = msg.split(";")[0].strip()
                    print(f"[wcl] {route[0]} refused: {first} - trying the next address")
                    problems.append(f"{route[0]} -> {first}")
                    continue
                raise RuntimeError("Warcraft Logs: " + msg)
            if getattr(self, "route", None) and route != self.route:
                print(f"[wcl] {route[0]} answered instead")
            if not getattr(self, "route", None):
                reports = (((data.get("data") or {}).get("reportData") or {}).get("reports") or {}).get("data")
                if reports == []:
                    problems.append(f"{route[0]} -> no logs for guild {WCL_GUILD_ID}")
                    continue
                self.route = route
                print(f"[wcl] using API {route[0]} (login on {route[1]})")
            return data["data"]
        if problems and all("points" in p.lower() for p in problems):
            pts = getattr(self, "points", None)
            left = f" Your hourly API points: {pts[0]}/{pts[1]} left." if pts and pts[1] else ""
            raise RuntimeError("Warcraft Logs refused the query on every address: "
                               + " | ".join(problems) + "." + left
                               + " This is a limit on their side, not your hourly points - try /lc_sync again later.")
        raise RuntimeError("Warcraft Logs: no working address. " + " | ".join(problems))

    async def _rankings(self, session, code: str, timeframe: str) -> dict:
        d = await self.gql(session, f"query($c: String!) {{ reportData {{ report(code: $c) {{ "
                                    f"rankings(timeframe: {timeframe}) }} }} }}", {"c": code})
        rankings = (d["reportData"]["report"] or {}).get("rankings") or {}
        return json.loads(rankings) if isinstance(rankings, str) else rankings

    async def _zones(self, session) -> dict[str, int]:
        if not getattr(self, "zones", None):
            d = await self.gql(session, "query { worldData { zones { id name } } }")
            zones = {}
            for z in (d.get("worldData") or {}).get("zones") or []:
                n = (z.get("name") or "").lower()
                key = ("Barrow Deeps" if "barrow" in n else "Hyjal Summit" if "hyjal" in n
                       else "Onyxia's Lair" if "onyxia" in n else None)
                if key and key not in zones:
                    zones[key] = int(z["id"])
            self.zones = zones
            print("[wcl] raid zones:", zones)
        return self.zones

    async def sync(self, force: bool = False, guild_only: bool | None = None) -> str:
        """force: fetch again even if fresh. guild_only: only the guild's members on Warcraft Logs
        (the automatic weekly sync); default: only when not forced."""
        """Same numbers as the guild rankings page: each player's Best Perf. Avg per raid,
        with the timeframe set to Today and to Historical."""
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=90)) as session:
            # hourly API points first, so every message can say how many are left
            rl = (await self.gql(session, "query { rateLimitData { limitPerHour pointsSpentThisHour pointsResetIn } }")
                  ).get("rateLimitData") or {}
            left = (rl.get("limitPerHour") or 0) - (rl.get("pointsSpentThisHour") or 0)
            self.points = (round(left), rl.get("limitPerHour"), rl.get("pointsResetIn"))
            print(f"[wcl] API points left this hour: {round(left)}/{rl.get('limitPerHour')}")

            q = """query($g: Int!) { reportData { reports(guildID: $g, limit: 25) {
                     data { code title startTime zone { id name }
                            guild { server { slug region { slug } } } } } } }"""
            reports = (await self.gql(session, q, {"g": WCL_GUILD_ID}))["reportData"]["reports"]["data"] or []
            if not reports:
                write_parse_file({}, "no logs yet", "", "")
                self.last_status = "no logs found for the guild"
                return self.last_status
            # the latest log of the chosen raid (Hyjal Summit), else simply the latest log
            key = WCL_RAID.split()[0].lower()
            rep = next((r for r in reports if key in ((r.get("zone") or {}).get("name") or "").lower()), reports[0])
            zones = await self._zones(session)
            zones = {r: z for r, z in zones.items() if r == WCL_RAID}
            if not zones:
                raise RuntimeError(f"Warcraft Logs didn't list {WCL_RAID} as a raid")

            # who was in the latest log: the log's player list (cheap - no rankings database)
            gsrv = ((rep.get("guild") or {}).get("server") or {})
            region = ((gsrv.get("region") or {}).get("slug") or "").lower()
            d = await self.gql(session, """query($c: String!) { reportData { report(code: $c) {
                     masterData { actors(type: "Player") { name server subType } } } } }""", {"c": rep["code"]})
            actors = ((((d.get("reportData") or {}).get("report") or {}).get("masterData") or {}).get("actors")) or []
            players: dict[str, dict] = {}
            for a in actors:
                name = a.get("name")
                cls = (a.get("subType") or "").upper().replace(" ", "")
                if not name or cls in ("", "UNKNOWN", "NPC", "PET"):
                    continue
                srv = a.get("server") or gsrv.get("slug") or ""
                players.setdefault(name, {"class": a.get("subType"), "zones": {},
                                          "server": {"slug": srv, "region": region}})
            in_log = set(players)

            # the guild's members on Warcraft Logs
            WCL_CLASS = {1: "Death Knight", 2: "Druid", 3: "Hunter", 4: "Mage", 5: "Monk", 6: "Paladin",
                         7: "Priest", 8: "Rogue", 9: "Shaman", 10: "Warlock", 11: "Warrior"}
            members: dict[str, dict] = {}
            try:
                page = 1
                while page <= 10:
                    d = await self.gql(session, """query($g: Int!, $p: Int!) { guildData { guild(id: $g) {
                             members(limit: 100, page: $p) { has_more_pages
                               data { name classID server { slug region { slug } } } } } } }""",
                                       {"g": WCL_GUILD_ID, "p": page})
                    mem = ((((d.get("guildData") or {}).get("guild") or {}).get("members")) or {})
                    for mbr in mem.get("data") or []:
                        if mbr.get("name"):
                            srv = mbr.get("server") or {}
                            members[mbr["name"]] = {
                                "class": WCL_CLASS.get(mbr.get("classID")), "zones": {},
                                "server": {"slug": srv.get("slug") or gsrv.get("slug") or "",
                                           "region": ((srv.get("region") or {}).get("slug") or region).lower()}}
                    if not mem.get("has_more_pages"):
                        break
                    page += 1
                print(f"[wcl] guild members on Warcraft Logs: {len(members)}")
            except RuntimeError as e:
                print("[wcl] couldn't get the guild's members:", e)
            only_guild = (guild_only if guild_only is not None else not force) and bool(members)
            if only_guild:
                # the automatic sync: only the guild's members
                players = {n: dict(p, **({"class": players[n]["class"]} if n in players and players[n].get("class") else {}))
                           for n, p in members.items()}
            else:
                for n, p in members.items():
                    players.setdefault(n, p)
            # + players from your raids (addon) and the ones added with /lc_add
            extra = {}
            if not only_guild:
                for name, s in addon_seen_players().items():
                    extra[name] = s
                for name, s in load_extra_players().items():
                    extra[name] = dict(s, manual=True)
            added = []
            for name, s in extra.items():
                if any(_same_player(name, p) for p in players):
                    continue
                players[name] = {"class": s.get("class"), "zones": {}, "extra": True, "manual": s.get("manual"),
                                 "server": {"slug": _slug(s.get("realm")) or gsrv.get("slug") or "",
                                            "region": (s.get("region") or region or "").lower()}}
                added.append(name)
            hidden = addon_hidden_players()
            if hidden:
                for n in list(players):
                    if n.lower() in hidden or any(_same_player(n, h) and " " not in h for h in hidden):
                        players.pop(n)
                        if n in added:
                            added.remove(n)
            if added:
                print(f"[wcl] also looking up {len(added)} players from your raids / /lc_add: {', '.join(sorted(added))}")
            if not players:
                raise RuntimeError("Warcraft Logs: the latest log has no players listed")

            if True:                       # read the file every sync, so changes to it are picked up
                try:
                    raw = json.loads(WCL_CACHE_FILE.read_text(encoding="utf-8"))
                    if raw.pop("_version", None) != 2:
                        raw = {}                     # numbers from before "DPS only" - refetch
                    self.cache = {n: {k: tuple(v) for k, v in d.items()} for n, d in raw.items()}
                except Exception:
                    self.cache = {}
            cache = self.cache     # name -> {"today": (time, value), "hist": (time, value)}
            now = time.time()

            # Best Perf. Avg per raid, Today and Historical
            def char_ref(p):
                if p.get("id"):
                    return f"character(id: {int(p['id'])})"
                srv = p.get("server") or {}
                slug = (srv.get("slug") or srv.get("name") or "").lower().replace(" ", "-").replace("'", "")
                return (f'character(name: {json.dumps(p["_name"])}, serverSlug: {json.dumps(slug)}, '
                        f'serverRegion: {json.dumps((srv.get("region") or "").lower())})')

            # players the bot already has numbers for stay, even when they're not in the latest log
            for n, c in (list(cache.items()) if not only_guild else []):
                if n.startswith("_") or not isinstance(c, dict):
                    continue
                has = any(c.get(k) and c[k][1] is not None for k in ("today", "hist"))
                if not has or any(_same_player(n, p) for p in players):
                    continue
                if n.lower() in hidden or any(_same_player(n, h) and " " not in h for h in hidden):
                    continue
                players[n] = {"class": c.get("class"), "zones": {}, "extra": True, "known": True,
                              "server": {"slug": gsrv.get("slug") or "", "region": region}}
            healers = load_healers()
            for n, p in players.items():
                if any(_same_player(n, h) for h in healers):
                    p["healer"] = True
            names = sorted(players)
            todo = []          # (name, timeframe) pairs that need fresh numbers
            for n in names:
                players[n]["_name"] = n
                c = cache.get(n, {})
                if players[n].get("healer") and (c.get("role") or (0, None))[1] != "healer":
                    c = cache[n] = {}
                if now - c.get("today", (0, None))[0] > WCL_TODAY_MINUTES * 60:
                    todo.append((n, "Today"))
                hist_age = WCL_TODAY_MINUTES * 60 if force else WCL_HIST_HOURS * 3600
                if now - c.get("hist", (0, None))[0] > hist_age:
                    todo.append((n, "Historical"))
            # players with no numbers yet first, then the oldest - so if Warcraft Logs stops
            # answering halfway, the next sync carries on where this one stopped
            todo.sort(key=lambda t: (cache.get(t[0], {}).get(t[1] == "Today" and "today" or "hist") or (0, None))[0])
            if todo and left < len(todo) * 3 + 20:
                mins = int((rl.get("pointsResetIn") or 3600) / 60) + 1
                raise RuntimeError(f"Warcraft Logs: only {round(left)} API points left this hour - "
                                   f"skipping until they refill (about {mins} min).")

            zid = next(iter(zones.values()))
            partial = None
            not_found: set[str] = set()
            for i in range(0, len(todo), 8):
                batch = todo[i:i + 8]
                # DPS parse first; tank parse only for players without a DPS parse; no healer parses
                # healers (/lc_healer): their healing parse instead
                parts = [(f"p{j}: {char_ref(players[n])} {{ "
                          f"h: zoneRankings(zoneID: {zid}, timeframe: {tf}, role: Healer, metric: hps) }}")
                         if players[n].get("healer") else
                         (f"p{j}: {char_ref(players[n])} {{ "
                          f"d: zoneRankings(zoneID: {zid}, timeframe: {tf}, role: DPS, metric: dps) "
                          f"t: zoneRankings(zoneID: {zid}, timeframe: {tf}, role: Tank) }}")
                         for j, (n, tf) in enumerate(batch)]
                try:
                    d = await self.gql(session, "query { characterData { " + " ".join(parts) + " } }")
                except RuntimeError as e:
                    if "points" not in str(e).lower():
                        raise
                    partial = (i, len(todo))
                    print(f"[wcl] stopped after {i} of {len(todo)} lookups: {e}")
                    break

                def best(zr):
                    if isinstance(zr, str):
                        zr = json.loads(zr)
                    v = (zr or {}).get("bestPerformanceAverage")
                    return round(float(v), 1) if isinstance(v, (int, float)) and v > 0 else None

                for j, (n, tf) in enumerate(batch):
                    raw_ch = (d.get("characterData") or {}).get(f"p{j}")
                    if raw_ch is None and players[n].get("extra"):
                        not_found.add(n)
                    ch = raw_ch or {}
                    if players[n].get("healer"):
                        v, role = best(ch.get("h")), "healer"
                    else:
                        v, role = best(ch.get("d")), "dps"
                        if v is None:
                            v, role = best(ch.get("t")), "tank"
                    fresh = v is not None          # Warcraft Logs actually sent a number
                    c = cache.setdefault(n, {})
                    key = "today" if tf == "Today" else "hist"
                    if v is None and c.get(key) and c[key][1] is not None:
                        v = c[key][1]          # nothing new from Warcraft Logs: keep the last known number
                    c[key] = (now, v)
                    if players[n].get("healer"):
                        c["role"] = (now, "healer")
                    elif fresh and (tf == "Historical" or "role" not in c):
                        c["role"] = (now, role)      # tank only when there is no DPS parse
            try:
                WCL_CACHE_FILE.write_text(json.dumps({**cache, "_version": 2}), encoding="utf-8")
            except Exception as e:
                print("[wcl] could not save cache:", e)
            for n in names:
                c = cache.get(n, {})
                if players[n].get("class") and c:
                    c["class"] = players[n]["class"]
                vals = {k: c[k][1] for k in ("today", "hist") if c.get(k) and c[k][1] is not None}
                if vals:
                    players[n]["zones"][WCL_RAID] = vals
                if c.get("role"):
                    players[n]["role"] = c["role"][1]
                if players[n].get("healer"):
                    players[n]["role"] = "healer"

            try:
                WCL_CACHE_FILE.write_text(json.dumps({**cache, "_version": 2}), encoding="utf-8")
            except Exception:
                pass
            # players entered by hand (outside the guild): always on the list
            for name, m in load_manual_parses().items():
                if name.lower() in hidden:
                    continue                        # removed in the addon
                hit = next((p for p in players if _same_player(p, name)), None)
                if hit and players[hit]["zones"]:
                    continue                        # Warcraft Logs has numbers for them
                vals = {k: m[k] for k in ("today", "hist") if m.get(k) is not None}
                key = hit or name
                players[key] = {"class": m.get("class") or (players.get(key) or {}).get("class"),
                                "role": m.get("role") or "dps", "manual": True,
                                "zones": {WCL_RAID: vals} if vals else {}}
            # players from the addon's group list with no numbers at all aren't written out
            for n in list(players):
                p = players[n]
                if not p.get("manual") and n not in in_log and not p["zones"]:
                    players.pop(n)          # no parses and not in the latest log (e.g. alts)
            latest_raid = WCL_RAID
            when = time.strftime("%d/%m %H:%M", time.localtime(rep["startTime"] / 1000))
            label = f"{WCL_RAID} (log {when})"
            write_parse_file(players, label, rep["code"], latest_raid or "")
            y = next((players[n]["zones"] for n in players if n.lower().startswith("yarona")), None)
            if y:
                print("[wcl] example Yarona:", y)
            pts = getattr(self, "points", None)
            self.last_status = (f"synced {time.strftime('%H:%M')}: "
                                + (f"{len(members)} guild members" if only_guild else f"{len(in_log)} players from the latest log")
                                + f" ({label})"
                                + (f" - API points left this hour: {pts[0]}/{pts[1]}" if pts and pts[1] else ""))
            if added:
                self.last_status += f". Also looked up {len(added)} players who weren't in the log"
            if not_found:
                self.last_status += (". Not found on Warcraft Logs: " + ", ".join(sorted(not_found))
                                     + " - check the spelling / realm with /lc_add")
            if partial:
                self.last_status += (f". Warcraft Logs stopped answering after {partial[0]} of {partial[1]} "
                                     "parse lookups (their rankings limit) - the rest keep their last numbers. "
                                     "Run /lc_sync again later to fill them in.")
            return self.last_status


def _lua_str(s) -> str:
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def write_parse_file(players: dict, label: str, code: str, raid: str):
    def num(v):
        return "nil" if v is None else v
    lines = ["-- Written by RaidBot from Warcraft Logs. Do not edit - it is replaced on every sync.",
             "-- Best Perf. Avg (DPS parse; tank parse if no DPS parse), timeframe Today and Historical.",
             "LootCouncilForever_Parses = {",
             f"    updated = {int(time.time())},",
             f"    label = {_lua_str(label)},",
             f"    report = {_lua_str(code)},",
             f"    raid = {_lua_str(raid)},",
             f"    guild = {WCL_GUILD_ID},",
             "    players = {"]
    for name in sorted(players):
        p = players[name]
        zones = p.get("zones") or {}
        main = zones.get(raid) or {}
        zl = ", ".join(f"[{_lua_str(r)}] = {{ today = {num(v.get('today'))}, hist = {num(v.get('hist'))} }}"
                       for r, v in sorted(zones.items()))
        role = f"role = {_lua_str(p['role'])}, " if p.get("role") else ""
        lines.append(f"        [{_lua_str(name)}] = {{ class = {_lua_str(p.get('class') or '')}, {role}"
                     f"today = {num(main.get('today'))}, hist = {num(main.get('hist'))}, zones = {{ {zl} }} }},")
    lines += ["    },", "}", ""]
    PARSE_FILE.parent.mkdir(parents=True, exist_ok=True)
    tmp = PARSE_FILE.with_suffix(".tmp")
    tmp.write_text("\n".join(lines), encoding="utf-8")
    tmp.replace(PARSE_FILE)


WCL_EXTRA_FILE = BASE / "wcl_extra_players.json"   # players added with /lc_add
WCL_SEEN_DAYS = 14                                  # addon roster: players seen in the last N days


def _slug(realm: str) -> str:
    return (realm or "").strip().lower().replace(" ", "-").replace("'", "")


def load_extra_players() -> dict[str, dict]:
    try:
        return json.loads(WCL_EXTRA_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}


def save_extra_players(d: dict) -> None:
    WCL_EXTRA_FILE.write_text(json.dumps(d, indent=1, ensure_ascii=False), encoding="utf-8")


def addon_seen_players() -> dict[str, dict]:
    """Players the WoW addon saw in your raid group (saved when you /reload or log out)."""
    path = find_lc_file()
    if not path:
        return {}
    try:
        db = read_saved_variables(path).get("LootCouncilForeverDB") or {}
    except Exception as e:
        print("[wcl] could not read the addon's saved file:", e)
        return {}
    out, now = {}, time.time()
    for name, s in (db.get("seen") or {}).items():
        if isinstance(s, dict) and now - float(s.get("last") or 0) <= WCL_SEEN_DAYS * 86400:
            out[str(name)] = {"realm": s.get("realm") or "", "class": s.get("class")}
    return out


WCL_HEALERS_FILE = BASE / "wcl_healers.json"      # players set with /lc_healer
WCL_MANUAL_FILE = BASE / "wcl_manual.json"        # parses entered by hand (players outside the guild)


def load_manual_parses() -> dict[str, dict]:
    """{name: {class, role, today, hist}} - always written to the addon; for guild members a
    number from Warcraft Logs is used instead when there is one."""
    try:
        return json.loads(WCL_MANUAL_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}
DEFAULT_HEALERS = ["Nomad Nomadovich", "Mystic Ward", "Fried Kitty", "Ginger Ahmed"]


def load_healers() -> list[str]:
    try:
        return list(json.loads(WCL_HEALERS_FILE.read_text(encoding="utf-8")))
    except Exception:
        return list(DEFAULT_HEALERS)


def save_healers(names: list[str]) -> None:
    WCL_HEALERS_FILE.write_text(json.dumps(sorted(set(names)), indent=1, ensure_ascii=False), encoding="utf-8")


def addon_hidden_players() -> set[str]:
    """Players you removed from the addon's list (right-click). The bot skips them."""
    path = find_lc_file()
    if not path:
        return set()
    try:
        db = read_saved_variables(path).get("LootCouncilForeverDB") or {}
    except Exception:
        return set()
    return {str(n).lower() for n, v in (db.get("hidden") or {}).items() if v}


def _same_player(a: str, b: str) -> bool:
    a, b = a.lower(), b.lower()
    return a == b or a.replace(" ", "") == b.replace(" ", "") or a.split(" ")[0] == b.split(" ")[0]


WCL = WarcraftLogs()
_wcl_task: asyncio.Task | None = None


def _next_weekly_sync() -> float:
    """Seconds until the next Wednesday 16:00 (local PC time)."""
    import datetime as dt
    hh, mm = (int(x) for x in WCL_SYNC_TIME.split(":"))
    now = dt.datetime.now()
    target = now.replace(hour=hh, minute=mm, second=0, microsecond=0)
    target += dt.timedelta(days=(WCL_SYNC_DAY - now.weekday()) % 7)
    if target <= now:
        target += dt.timedelta(days=7)
    print(f"[wcl] next automatic sync: {target:%A %d/%m %H:%M}")
    return (target - now).total_seconds()


async def _wcl_loop():
    while True:
        await asyncio.sleep(_next_weekly_sync())
        for attempt in range(3):          # if it fails (e.g. no API points), retry after an hour
            try:
                print("[wcl]", await WCL.sync(force=True, guild_only=True))   # weekly: guild members only
                break
            except Exception as e:
                WCL.last_status = f"sync failed: {e}"
                print("[wcl] sync failed:", repr(e))
                await asyncio.sleep(3600)
        await asyncio.sleep(60)


# ---- BiS lists: WoWSims + Wowhead -> the addon's BiS.lua (weekly, same time as the parses)
BIS_FILE = PARSE_FILE.parent / "BiS.lua"
DATA_FILE = PARSE_FILE.parent / "Data.lua"
BIS_PAGES = BASE / "bis_pages"          # last downloaded Wowhead pages, to check what was read
_bis_task = None
_bis_status = "not synced yet"


async def bis_sync() -> str:
    global _bis_status
    import bis_import
    if not DATA_FILE.exists():
        raise RuntimeError(f"can't find the addon at {PARSE_FILE.parent}")
    report = await bis_import.sync(BIS_FILE, DATA_FILE, BIS_PAGES)
    _bis_status = f"synced {time.strftime('%d/%m %H:%M')}: " + report.splitlines()[0]
    return report


async def _bis_loop():
    while True:
        await asyncio.sleep(_next_weekly_sync() + 30)
        for attempt in range(3):
            try:
                print("[bis]", (await bis_sync()).replace("\n", " | "))
                break
            except Exception as e:
                print("[bis] sync failed:", repr(e))
                await asyncio.sleep(3600)
        await asyncio.sleep(60)


def start_bis_sync():
    global _bis_task
    if _bis_task is None or _bis_task.done():
        _bis_task = asyncio.create_task(_bis_loop())


def start_wcl_sync():
    global _wcl_task
    if not WCL.configured():
        print("[wcl] WCL_CLIENT_ID / WCL_CLIENT_SECRET not set in .env - parse sync is off")
        return
    if _wcl_task is None or _wcl_task.done():
        _wcl_task = asyncio.create_task(_wcl_loop())


@tree.command(name="lc_sync", description="Download the latest Warcraft Logs parses for the WoW addon now")
@app_commands.default_permissions(manage_messages=True)
async def lc_sync(interaction: discord.Interaction):
    if not WCL.configured():
        await interaction.response.send_message(
            "Warcraft Logs isn't set up yet: add `WCL_CLIENT_ID` and `WCL_CLIENT_SECRET` to the bot's `.env` file "
            "and restart the bot.", ephemeral=True)
        return
    await interaction.response.defer(ephemeral=True)
    try:
        status = await WCL.sync(force=True, guild_only=True)     # guild members only; the rest by hand
        await interaction.followup.send(f"✅ {status}. Type **/reload** in WoW to see it.")
    except Exception as e:
        await interaction.followup.send(f"❌ {e}")


@tree.command(name="lc_bis_sync", description="Download the latest BiS lists (WoWSims + Wowhead) for the WoW addon now")
@app_commands.default_permissions(manage_messages=True)
async def lc_bis_sync(interaction: discord.Interaction):
    await interaction.response.defer(ephemeral=True)
    try:
        report = await bis_sync()
        await interaction.followup.send(f"✅ BiS lists updated. {report}\nType **/reload** in WoW to see them.")
    except Exception as e:
        await interaction.followup.send(f"❌ BiS sync failed: {e}")


@tree.command(name="lc_add", description="Look up this player's parses too (e.g. a pug who isn't in your logs)")
@app_commands.describe(name="Character name, as on Warcraft Logs", realm="Realm (leave empty for your guild's realm)")
@app_commands.default_permissions(manage_messages=True)
async def lc_add(interaction: discord.Interaction, name: str, realm: str = ""):
    name = name.strip()
    if not name:
        await interaction.response.send_message("Give me a character name.", ephemeral=True)
        return
    d = load_extra_players()
    d[name] = {"realm": realm.strip()}
    save_extra_players(d)
    await interaction.response.send_message(
        f"✅ Added **{name}**{f' ({realm})' if realm else ''}. Run **/lc_sync** to get their parses, "
        f"then **/reload** in WoW. ({len(d)} added players: {', '.join(sorted(d))})", ephemeral=True)


@tree.command(name="lc_remove", description="Stop looking up a player you added with /lc_add")
@app_commands.default_permissions(manage_messages=True)
async def lc_remove(interaction: discord.Interaction, name: str):
    d = load_extra_players()
    key = next((k for k in d if k.lower() == name.strip().lower()), None)
    if not key:
        await interaction.response.send_message(
            f"**{name}** isn't on the list. Added players: {', '.join(sorted(d)) or 'none'}", ephemeral=True)
        return
    d.pop(key)
    save_extra_players(d)
    await interaction.response.send_message(f"✅ Removed **{key}**.", ephemeral=True)


@tree.command(name="lc_healer", description="Mark a player as a healer (healing parses) - or unmark them")
@app_commands.describe(name="Character name, e.g. Nomad Nomadovich")
@app_commands.default_permissions(manage_messages=True)
async def lc_healer(interaction: discord.Interaction, name: str):
    name = name.strip()
    hs = load_healers()
    hit = next((h for h in hs if h.lower() == name.lower()), None)
    if hit:
        hs.remove(hit)
        msg = f"✅ **{hit}** is no longer a healer (DPS / tank parses again)."
    else:
        hs.append(name)
        msg = f"✅ **{name}** is now a healer (healing parses)."
    save_healers(hs)
    await interaction.response.send_message(
        msg + f" Run **/lc_sync**, then **/reload** in WoW.\nHealers: {', '.join(sorted(hs)) or 'none'}", ephemeral=True)


@tree.command(name="renamarino", description="Show all RaidBot commands")
async def renamarino(interaction: discord.Interaction):
    e = discord.Embed(
        title="Renamarino - commands",
        description="I rename watched channels to the latest Raid-Helper event, "
                    "e.g. `onyxia-21-12-2026-sign-up`.",
        color=0x5865F2)
    e.add_field(name="/watch", value="Start auto-renaming this channel.", inline=False)
    e.add_field(name="/unwatch", value="Stop auto-renaming this channel.", inline=False)
    e.add_field(name="/watchlist", value="Show the channels I watch on this server.", inline=False)
    e.add_field(name="/rename_now", value="Rename this channel from the latest event right now.", inline=False)
    e.add_field(name="/preview", value="Show which name I would use, without renaming.", inline=False)
    e.add_field(name="/gate_setup", value="Give a role to people who click an emoji on a post (e.g. 🫡 in #raid-info).", inline=False)
    e.add_field(name="/gate_off", value="Stop giving that role.", inline=False)
    e.add_field(name="/post_lc_list", value="See the Loot Council item list from the WoW addon (only you see it).", inline=False)
    e.add_field(name="/post_lc_list_print", value="Moderators: post the Loot Council list in this channel for everyone.", inline=False)
    e.add_field(name="/lc_sync", value="Moderators: download the latest Warcraft Logs parses for the WoW addon now.", inline=False)
    e.add_field(name="/lc_bis_sync", value="Moderators: download the latest BiS lists (WoWSims + Wowhead) for the WoW addon now. Also runs every week with the parses.", inline=False)
    e.add_field(name="/lc_add", value="Moderators: also get parses for a player who isn't in your logs (name, realm).", inline=False)
    e.add_field(name="/lc_remove", value="Moderators: remove a player added with /lc_add.", inline=False)
    e.add_field(name="/lc_healer", value="Moderators: mark / unmark a player as a healer (healing parses).", inline=False)
    e.add_field(name="/renamarino", value="Show this list.", inline=False)
    e.set_footer(text="Needs: View Channel, Read Message History, Manage Channels. "
                      "Discord allows 2 renames per channel every 10 minutes.")
    await interaction.response.send_message(embed=e, ephemeral=True)


def wait_for_internet():
    """At Windows startup the network may not be ready yet."""
    for _ in range(60):
        try:
            socket.create_connection(("discord.com", 443), timeout=5).close()
            return
        except OSError:
            print("Waiting for internet...")
            time.sleep(10)


print(time.strftime("[%Y-%m-%d %H:%M] Starting RaidBot"))
wait_for_internet()
client.run(TOKEN)
