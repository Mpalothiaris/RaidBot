"""Download the BiS gear sets and write the addon's BiS.lua.

24 specs come from WoWSims (github.com/wowsims/forever). WoWSims has no raid list for the
other 7 specs, so those are read from the Wowhead Forever BiS guides. If a page can't be read,
that spec keeps its current list.
Your own picks in the addon (BiS by spec tab) are saved separately and stay on top.
"""
from __future__ import annotations

import collections
import json
import re
from pathlib import Path

import aiohttp

RAW = "https://raw.githubusercontent.com/wowsims/forever/master/"
DB_PATH = "assets/database/db.json"

# spec label in the addon -> (class, file in the WoWSims repo)
SOURCES = {
    "Balance Druid":         ("DRUID",   "ui/specs/druid/balance/defaults.siml"),
    "Hunter (Weave)":        ("HUNTER",  "ui/specs/hunter/dps/gear_sets/bis_weave.gear.siml"),
    "Hunter (Ranged)":       ("HUNTER",  "ui/specs/hunter/dps/gear_sets/bis_turret.gear.siml"),
    "Hunter (Melee)":        ("HUNTER",  "ui/specs/hunter/dps/gear_sets/bis_melee.gear.siml"),
    "Arcane Mage":           ("MAGE",    "ui/specs/mage/dps/gear_sets/raidArcane.gear.json"),
    "Fire Mage":             ("MAGE",    "ui/specs/mage/dps/gear_sets/raidFire.gear.json"),
    "Frost Mage":            ("MAGE",    "ui/specs/mage/dps/gear_sets/raidFrost.gear.json"),
    "Ret Paladin":           ("PALADIN", "ui/specs/paladin/retribution/gear_sets/p1_unsealed_wrath.gear.siml"),
    "Shockadin":             ("PALADIN", "ui/specs/paladin/retribution/gear_sets/p1_holy_shock.gear.siml"),
    "Shadow Priest":         ("PRIEST",  "ui/specs/priest/dps/defaults.siml"),
    "Rogue (Mutilate)":      ("ROGUE",   "ui/specs/rogue/dps/gear_sets/muti/muti.gear.json"),
    "Rogue (Combat)":        ("ROGUE",   "ui/specs/rogue/dps/gear_sets/sinister/sinister_ar.gear.json"),
    "Rogue (Subtlety)":      ("ROGUE",   "ui/specs/rogue/dps/gear_sets/hemo/hemo.gear.json"),
    "Elemental Shaman":      ("SHAMAN",  "ui/specs/shaman/elemental/defaults.siml"),
    "Enhancement Shaman":    ("SHAMAN",  "ui/specs/shaman/enhancement/defaults.siml"),
    "Affliction Warlock":    ("WARLOCK", "ui/specs/warlock/dps/gear_sets/aff_wrack.gear.json"),
    "Demo Warlock (Fire)":   ("WARLOCK", "ui/specs/warlock/dps/gear_sets/demo_fire_brand.gear.json"),
    "Demo Warlock (Shadow)": ("WARLOCK", "ui/specs/warlock/dps/gear_sets/demo_shadow_brand.gear.json"),
    "Destro Warlock":        ("WARLOCK", "ui/specs/warlock/dps/gear_sets/destro.gear.json"),
    "Fury Warrior":          ("WARRIOR", "ui/specs/warrior/dps/gear_sets/bis_fury.gear.json"),
    "Fury Warrior (2H)":     ("WARRIOR", "ui/specs/warrior/dps/gear_sets/bis_fury_2h.gear.json"),
    "Arms Warrior":          ("WARRIOR", "ui/specs/warrior/dps/gear_sets/bis_arms.gear.json"),
    "Prot Warrior":          ("WARRIOR", "ui/specs/warrior/protection/gear_sets/bis_balanced.gear.json"),
    "Prot Warrior (Off.)":   ("WARRIOR", "ui/specs/warrior/protection/gear_sets/bis_offensive.gear.json"),
}

# specs WoWSims has no raid list for: read from the Wowhead Forever BiS guides
# (first gear set table under "Best in Slot Gear Sets" = the Phase 1 raid set).
# The bot tries each address until one works.
# Feral Cat Druid is never imported: you set it yourself (BiS by spec tab), it keeps its list.
WH = "https://www.wowhead.com/forever/guide/classes/"
WOWHEAD = {
    "Resto Druid":     ("DRUID",   ["druid/restoration/bis-gear"]),
    "Bear Druid":      ("DRUID",   ["druid/feral/bis-gear-tank"]),
    "Holy Paladin":    ("PALADIN", ["paladin/holy/bis-gear"]),
    "Prot Paladin":    ("PALADIN", ["paladin/protection/bis-gear"]),
    "Holy Priest":     ("PRIEST",  ["priest/holy/bis-gear"]),
    "Resto Shaman":    ("SHAMAN",  ["shaman/restoration/bis-gear"]),
}
# Wowhead refuses downloads from the bot (HTTP 403), so this is off: those specs keep their
# lists, and Claude can update them from the Wowhead pages on request. Set to True to try again.
WOWHEAD_ENABLED = False
WH_HEADERS = {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                            "(KHTML, like Gecko) Chrome/131.0 Safari/537.36",
              "Accept-Language": "en-US,en;q=0.9"}

# WoWSims slot order (json lists) / slot names (siml) -> WoW inventory slot
SLOT_ORDER = ["head", "neck", "shoulder", "back", "chest", "wrist", "hands", "waist", "legs", "feet",
              "finger1", "finger2", "trinket1", "trinket2", "main_hand", "off_hand", "ranged"]
INV_SLOT = {"head": 1, "neck": 2, "shoulder": 3, "back": 15, "chest": 5, "wrist": 9, "hands": 10,
            "waist": 6, "legs": 7, "feet": 8, "finger1": 11, "finger2": 12, "trinket1": 13,
            "trinket2": 14, "main_hand": 16, "off_hand": 17, "ranged": 18}
SLOT_LABEL = {1: "Head", 2: "Neck", 3: "Shoulders", 15: "Back", 5: "Chest", 9: "Wrist", 10: "Hands",
              6: "Waist", 7: "Legs", 8: "Feet", 11: "Ring 1", 12: "Ring 2", 13: "Trinket 1",
              14: "Trinket 2", 16: "Main Hand", 17: "Off Hand", 18: "Ranged/Relic"}

RAID_ZONES = {16597: "Hyjal Summit", 16871: "Barrow Deeps", 2159: "Onyxia's Lair"}
GROUP = {"WARRIOR": "Harbinger", "SHAMAN": "Harbinger", "WARLOCK": "Harbinger",
         "PALADIN": "Sentinel", "ROGUE": "Sentinel", "PRIEST": "Sentinel",
         "HUNTER": "Warden", "MAGE": "Warden", "DRUID": "Warden"}
TOKEN_WORD = {1: "Helm", 3: "Pauldrons", 5: "Chestguard", 7: "Gloves", 9: "Leggings", 10: "Boots"}


def _slug(name: str) -> str:
    s = name.lower().replace("'", "")
    return re.sub(r"[^a-z0-9]+", "_", s).strip("_")


def _q(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


class _DB:
    def __init__(self, db: dict):
        self.items = db["items"]
        self.byid = {it["id"]: it for it in self.items}
        self.slugs = collections.defaultdict(list)
        for it in self.items:
            self.slugs[_slug(it["name"])].append(it)
        self.zone = {z["id"]: z["name"] for z in db.get("zones") or []}
        self.npc = {n["id"]: n.get("name") for n in db.get("npcs") or [] if isinstance(n, dict)}

    @staticmethod
    def ilvl(it):
        for v in (it.get("scalingOptions") or {}).values():
            if "ilvl" in v:
                return v["ilvl"]
        return 0

    @staticmethod
    def raid_drop(it):
        return any((s.get("drop") or {}).get("zoneId") in RAID_ZONES for s in it.get("sources") or [])

    def resolve(self, token: str):
        """A WoWSims siml item name (slug) -> item id."""
        c = self.slugs.get(token)
        if c and len(c) == 1:
            return c[0]["id"]
        m = re.match(r"^(.*)_(\d{3,7})$", token)
        if m and int(m.group(2)) in self.byid and _slug(self.byid[int(m.group(2))]["name"]) == m.group(1):
            return int(m.group(2))
        m = re.match(r"^(.*)_ilvl(\d+)$", token)
        if m and m.group(1) in self.slugs:
            c = [it for it in self.slugs[m.group(1)] if self.ilvl(it) == int(m.group(2))]
            if c:
                return c[0]["id"]
            c = self.slugs[m.group(1)]
            return (next((x for x in c if self.raid_drop(x)), None) or max(c, key=self.ilvl))["id"]
        if c:
            return (next((x for x in c if self.raid_drop(x)), None) or max(c, key=self.ilvl))["id"]
        return self.fuzzy(token)

    def fuzzy(self, token: str):
        """Last try for names written differently, e.g. "brilliant_watchers_signet_ilvl65" for
        "Watcher's Signet of Brilliance": every word has to start like a word of the item name."""
        m = re.match(r"^(.*)_ilvl(\d+)$", token)
        want_ilvl = int(m.group(2)) if m else None
        words = [w for w in (m.group(1) if m else token).split("_") if w != "of"]
        hits = []
        for slug, items in self.slugs.items():
            iw = [w for w in slug.split("_") if w != "of"]
            if len(iw) != len(words):
                continue
            if all(any(w[:5] == x[:5] for x in iw) for w in words):
                hits += items
        if not hits:
            return None
        if want_ilvl:
            exact = [it for it in hits if self.ilvl(it) == want_ilvl]
            if exact:
                return exact[0]["id"]
        return (next((x for x in hits if self.raid_drop(x)), None) or max(hits, key=self.ilvl))["id"]

    def source_text(self, it):
        for s in it.get("sources") or []:
            if "drop" in s:
                d = s["drop"]
                z, n = self.zone.get(d.get("zoneId"), ""), self.npc.get(d.get("npcId"))
                return f"{z} - {n}" if n and z else (z or "Drop")
        for s in it.get("sources") or []:
            for key, text in (("crafted", "Crafted"), ("quest", "Quest"), ("rep", "Reputation"),
                              ("soldBy", "Vendor"), ("pvp", "PvP")):
                if key in s:
                    return text
        return ""


def parse_gear(path: str, text: str, db: _DB) -> tuple[dict[int, int], list[str]]:
    """-> {inventory slot: item id}, [names that couldn't be found]"""
    out, missing = {}, []
    if path.endswith(".json"):
        for i, x in enumerate(json.loads(text).get("items") or []):
            if i < len(SLOT_ORDER) and x.get("id"):
                out[INV_SLOT[SLOT_ORDER[i]]] = int(x["id"])
        return out, missing
    if "gear:" in text:                       # defaults.siml: only the gear: block
        text = text.split("gear:", 1)[1]
        text = re.split(r"\n\S", text, maxsplit=1)[0]
    for line in text.splitlines():
        m = re.match(r"^\s*(" + "|".join(SLOT_ORDER) + r")\s+([a-z0-9_]+)", line)
        if m:
            iid = db.resolve(m.group(2))
            if iid:
                out[INV_SLOT[m.group(1)]] = iid
            else:
                missing.append(m.group(2))
    return out, missing


ARMOR_SLOT = {1: 1, 2: 2, 3: 3, 4: 15, 5: 5, 6: 9, 7: 10, 8: 6, 9: 7, 10: 8}   # WoWSims item type -> slot


def _slot_for(it: dict, slots: dict, db: _DB, counts: dict):
    t = it.get("type")
    if t in ARMOR_SLOT:
        return ARMOR_SLOT[t]
    if t == 11:
        return 11 + counts.get(11, 0)
    if t == 12:
        return 13 + counts.get(12, 0)
    if t == 14:
        return 18
    if t == 13:
        h = it.get("handType")
        main = db.byid.get(slots.get(16)) or {}
        if h == 3 or (h == 2 and 16 in slots and main.get("handType") != 4):
            return 17
        return 16
    return None


def parse_wowhead(html: str, db: _DB) -> dict[int, int]:
    """The first complete gear table on a Wowhead BiS guide (the Phase 1 raid set).
    Item links in page order are placed in slots by item type; a run of links stops where a slot
    is taken twice. The first run that fills 15+ slots is the table, so headings and items
    mentioned in the text around it don't matter."""
    links = []
    for m in re.finditer(r"item[=:](\d+)", html):
        iid = int(m.group(1))
        if links and links[-1][0] == iid:
            continue                      # icon + name link to the same item
        it = db.byid.get(iid)
        if it and _slot_for(it, {}, db, {}) is not None:
            links.append((iid, it))       # skips enchants, gems and other links

    def run_from(i):
        slots, counts = {}, {}
        for iid, it in links[i:]:
            slot = _slot_for(it, slots, db, counts)
            t = it.get("type")
            if t == 13 and slot in slots and iid not in slots.values():
                continue                  # an "Alternative" weapon row: keep the first one
            if (slot in slots or slot > 18 or iid in slots.values()
                    or (t in (11, 12) and counts.get(t, 0) >= 2)):
                break
            slots[slot] = iid
            if t in (11, 12):
                counts[t] = counts.get(t, 0) + 1
        return slots

    best: dict[int, int] = {}
    for i in range(len(links)):
        slots = run_from(i)
        if len(slots) >= 15:
            return slots
        if len(slots) > len(best):
            best = slots
    if len(best) >= 12:
        return best
    return parse_wowhead_per_slot(html, db)


def parse_wowhead_per_slot(html: str, db: _DB) -> dict[int, int]:
    """Pages with one table per slot (BiS first, then Great / Good / Option): the first item
    of each slot. Starts at the first slot table, so items named in the intro are skipped."""
    m = re.search(r"Best Weapons|Best in Slot Head|Head Armor|>\s*Head\s*<|\]\s*Head\s*\[", html)
    start = m.start() if m else 0
    slots: dict[int, int] = {}
    counts: dict[int, int] = {}
    last = None
    for mm in re.finditer(r"item[=:](\d+)", html[start:]):
        iid = int(mm.group(1))
        if iid == last or iid in slots.values():
            continue
        last = iid
        it = db.byid.get(iid)
        if not it:
            continue
        t = it.get("type")
        if t in (11, 12):
            if counts.get(t, 0) >= 2:
                continue
            slot = (11 if t == 11 else 13) + counts.get(t, 0)
            counts[t] = counts.get(t, 0) + 1
        else:
            slot = _slot_for(it, slots, db, counts)
            if slot is None or slot in slots or slot > 18:
                continue
        slots[slot] = iid
    return slots if len(slots) >= 12 else {}


def raid_items_from_data_lua(text: str) -> dict[int, str]:
    return {int(i): n for i, n in re.findall(r'\{ "[^"]+", "[^"]+", (\d+), "([^"]*)" \}', text)}


def build_lua(sets: dict[str, tuple[str, dict[int, int]]], db: _DB, raid_items: dict[int, str],
              kept_lines: list[str]) -> str:
    token_id = {n: i for i, n in raid_items.items() if n.startswith("Corrupted ")}

    def token_for(it, cls):
        if not it.get("setName") or it.get("type") not in TOKEN_WORD:
            return None
        if not any(db.raid_drop(v) for v in db.slugs.get(_slug(it["name"]), [it])):
            return None
        return token_id.get(f"Corrupted {TOKEN_WORD[it['type']]} of the {GROUP[cls]}")

    lines = ["-- Best-in-slot per spec. Written by RaidBot (/lc_bis_sync) - replaced on every BiS sync.",
             "-- From WoWSims Forever (github.com/wowsims/forever) and, for specs WoWSims has no raid",
             "-- list for, the Wowhead Forever BiS guides. Your own picks (BiS by spec tab) stay on top.",
             "local ADDON, ns = ...",
             "ns.BIS = {}   -- filled by the addon from ns.BIS_SETS",
             "",
             "-- Full BiS set per spec, by inventory slot: { itemID, name, raid item to jump to (or token), source }",
             "ns.BIS_SETS = {"]
    body = list(kept_lines)
    for label, (cls, slots) in sets.items():
        parts = []
        for slot in sorted(slots):
            iid = slots[slot]
            it = db.byid.get(iid) or {"name": f"item {iid}"}
            tok = token_for(it, cls) if "type" in it else None
            jump = iid if iid in raid_items else tok
            where = "" if jump else db.source_text(it)
            parts.append("[%d] = { %d, %s, %s, %s }" % (slot, iid, _q(it["name"]), jump or "nil", _q(where)))
        body.append("    [%s] = { class = %s, slots = { %s } }," % (_q(label), _q(cls), ", ".join(parts)))
    body.sort(key=lambda l: l.split('"')[1])
    return "\n".join(lines + body + ["}", ""])


def read_sets(lua_text: str) -> dict[str, tuple[str, dict[int, int], str]]:
    """Current BiS.lua -> {label: (class, {slot: itemID}, the whole line)}"""
    out = {}
    for line in lua_text.splitlines():
        m = re.match(r'^    \["([^"]+)"\] = \{ class = "(\w+)", slots = \{(.*)\} \},\s*$', line)
        if m:
            slots = {int(s): int(i) for s, i in re.findall(r"\[(\d+)\] = \{ (\d+),", m.group(3))}
            out[m.group(1)] = (m.group(2), slots, line)
    return out


async def sync(bis_file: Path, data_lua: Path, page_dir: Path | None = None) -> str:
    """Download WoWSims, write BiS.lua, return a short report."""
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=180)) as session:
        async def get(path):
            async with session.get(RAW + path) as r:
                if r.status != 200:
                    raise RuntimeError(f"WoWSims: {path} -> HTTP {r.status}")
                return await r.text()
        db = _DB(json.loads(await get(DB_PATH)))
        texts = {label: await get(path) for label, (_, path) in SOURCES.items()}

        # Wowhead pages for the specs WoWSims doesn't have
        pages: dict[str, tuple[str, str]] = {}
        wh_problems = []
        if page_dir:
            page_dir.mkdir(parents=True, exist_ok=True)
        for label, (_, paths) in (WOWHEAD.items() if WOWHEAD_ENABLED else []):
            for p in paths:
                try:
                    async with session.get(WH + p, headers=WH_HEADERS) as r:
                        html = await r.text() if r.status == 200 else ""
                        status = r.status
                except Exception as e:
                    html, status = "", type(e).__name__
                if html and "Best in Slot" in html:
                    pages[label] = (p, html)
                    if page_dir:
                        (page_dir / (re.sub(r"[^A-Za-z0-9]+", "_", label) + ".html")).write_text(html, encoding="utf-8")
                    break
            else:
                wh_problems.append(f"{label}: Wowhead page not found ({status})")

    raid_items = raid_items_from_data_lua(data_lua.read_text(encoding="utf-8"))
    current = read_sets(bis_file.read_text(encoding="utf-8")) if bis_file.exists() else {}

    sets, problems = {}, []
    for label, (cls, path) in SOURCES.items():
        slots, missing = parse_gear(path, texts[label], db)
        if len(slots) < 12:               # something is off with that file - keep the old list
            problems.append(f"{label}: only {len(slots)} items found, kept the old list")
            continue
        if missing:
            problems.append(f"{label}: couldn't find {', '.join(missing)}")
        sets[label] = (cls, slots)
    wowhead_ok = []
    for label, (cls, _) in WOWHEAD.items():
        if label not in pages:
            continue
        slots = parse_wowhead(pages[label][1], db)
        if len(slots) < 12:
            problems.append(f"{label}: couldn't read the Wowhead table ({len(slots)} items), kept the old list")
            continue
        sets[label] = (cls, slots)
        wowhead_ok.append(label)
    problems += wh_problems
    kept = [line for label, (_, _, line) in current.items() if label not in sets]

    changes = []
    for label, (cls, slots) in sorted(sets.items()):
        old = current.get(label)
        if not old:
            changes.append(f"{label}: new")
            continue
        diff = [SLOT_LABEL.get(s, str(s)) for s in sorted(set(slots) | set(old[1]))
                if slots.get(s) != old[1].get(s)]
        if diff:
            changes.append(f"{label}: {', '.join(diff)}")

    text = build_lua(sets, db, raid_items, kept)
    tmp = bis_file.with_suffix(".tmp")
    tmp.write_text(text, encoding="utf-8")
    tmp.replace(bis_file)

    report = (f"{len(sets) - len(wowhead_ok)} specs from WoWSims"
              + (f", {len(wowhead_ok)} from Wowhead" if wowhead_ok else "")
              + (f", {len(kept)} kept as they were (healers, Bear, Prot Paladin, Feral Cat)" if kept else "") + ".")
    report += ("\nChanged: " + "; ".join(changes)) if changes else "\nNo changes since the last BiS sync."
    if problems:
        report += "\nNote: " + "; ".join(problems)
    return report
