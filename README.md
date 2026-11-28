# VocVendor

I make these addons for myself. You might find them useful too.

Every vendor visit ends the same way: sell the grays, repair, move on.
VocVendor does that the moment the window opens, but the selling is
the small part. Junk is a definition you control, not a fixed pile of
grays, and everything that is not junk gets a verdict instead of a
sale. Worth more at auction: held back, with its reason. Worth more
as shards: sent to the disenchant list. Heirloom, set piece,
uncollected appearance: protected, always. What is left sells, the
repair runs on the proceeds, and one chat line reports the take.

## Install

Download the latest zip from [GitHub
Releases](https://github.com/vocino/vocvendor/releases), copy the
folder into `Interface/AddOns`, and make sure it is named `VocVendor`
(the folder name must match the `.toc` file). The same package runs
on Retail and on the Forever client.

## Use

Open any vendor. Junk sells, gear repairs (guild funds first when the
guild allows it), and one chat line reports the take at close. Gear kept for
disenchanting opens a click-to-disenchant list instead of a chat line:
click an item to disenchant it. The native Sell
Junk button keeps working and gains your definition: with old gear in
it, the click lists the items and asks before selling. The merchant window
grows a search box that dims goods that do not match as you type, like the
bag search. On the Forever client, hunters also get a Fill Ammo button
on vendors that sell usable arrows or bullets: one click buys the best
usable ammo until the quiver or ammo pouch holds full stacks. The addon
compartment on the minimap opens the settings, or the disenchant list
while kept gear waits.

```
/vv               sell junk now
/vv on|off        auto-sell junk on vendor visits
/vv repair        repair now
/vv disenchant    open the disenchant list
/vv destroy       delete dead expansion items (Retail, confirms each)
/vv consume       sell losing consumables
/vv use           use best consumables (refresh macros)
/vv ammo          fill quiver or ammo pouch with the best ammo here
/vv protect       open the keeps list (names, shift-click, commas ok)
/vv diag          show consumable ranks
/vv why           explain each gear verdict
/vv dismiss-new   clear all New tags
/vv config        open Settings > AddOns > VocVendor
/vv help          this list (/vocvendor works too)
```

## Config

Settings > AddOns > VocVendor, or `/vv config`:

- Auto-sell junk (default on)
- Auto-repair (default on)
- Guild funds first (default on)
- Chat announcements (default on)
- Old gear counts as junk (default off)
- Old gear ilvl gap (1-100, default 30: 1 sells anything worse than equipped; advisor-scored gear sells on a strictly lower score instead)
- Also sell Bind on Equip (default off: BoE can sell on the auction house)
- Also sell Warbound (default off: alts can use it through the warbank)
- Compare auction prices (default on: with Auctionator, TradeSkillMaster, or Oribos Exchange installed, gear worth more on the auction house is held back with its reason instead of sold)
- Sell when vendor beats auction (default off: with the same price data, bag items the vendor buys for more than the auction house nets after the 5% cut sell with junk. Items without price data keep)
- Keep disenchantable gear (default on: enchanters disenchant it from the list instead of selling it)
- Sell losing consumables (default on: keep one stack of the strongest food, flask, potion and more; the rest sells with junk. Unrecognized and special items never sell)
- Auto-sell losing consumables (default off: sell them automatically on every vendor visit. Off shows a confirm list first)
- Maintain use macros (default off: keep VV Food, VV Drink, VV Health, VV Mana and VV Bandage pointed at the strongest consumable in each slot. They update when your bags change)
- Show Fill Ammo button (default on: hunters on the Forever client see a Fill Ammo button on vendors that sell usable arrows or bullets)
- Vendor <expansion> items (Retail only; default off, all twelve from Classic to Midnight): check an expansion to sell everything the vendor buys from it, whatever the type. All keep gates still hold; dead leftovers the vendor refuses collect for confirmed delete instead. Hidden on the Forever client, which has no expansions

Every change applies at once. Child options disable while their parent
is off (old-gear details need old gear, auto-selling consumables
needs the consumable sale, guild funds need auto-repair). New settings announce once in
chat with a New tag that expires after a week; `/vv dismiss-new`
clears every tag at once. Sale-expanding settings never auto-enable:
a new sale category stays off until you check it.

## How it works

Grays go through Blizzard's own junk sale, the same call the Sell
Junk button makes (kept grays sit out while the rest sell one by one). Old gear is weapons and armor at least the
configured gap below everything you wear in that slot (when a gear advisor
scores both items, anything it scores strictly lower sells instead), never
heirlooms, never profession tools (fishing poles, skinning knives,
mining picks, and profession tools and gear are tools, not gear,
whatever is equipped), never anything in a saved equipment
set, never anything Zygor Gear Advisor rates an upgrade when it is
installed (the same veto Pawn gives on retail, and AutoGear on Forever), never anything
Pawn flags as an upgrade when Pawn is
installed, never BoE or Warbound unless you opt them in, and never an
uncollected transmog appearance, toy, or pet. On Retail, check an
expansion and the gap no longer applies to it: every vendorable item
from a checked expansion sells, whatever the type, except confidently
placed consumables, which defer to the consumable sale (winners keep
their stack there instead), with the same gates holding
(equipment sets, transmog and toys and pets, Pawn and Zygor upgrades, live quest
items, heirlooms, profession tools, auction value). Disenchantables still divert to the
disenchant list first for enchanters. Each
candidate is re-checked by bag slot right before it sells, so a bag
that shifted between the dry run and the click never sells the wrong
item. When Auctionator, TradeSkillMaster, or Oribos Exchange is installed, old gear worth more on the auction house (sold directly, or disenchanted first, net of the 5% auction cut) is held back with its reason instead of sold. With Sell when vendor beats auction checked, the reverse also sells: bag items the vendor buys for more than the auction house nets go with the junk, whatever their age, with the same keep gates holding (equipment sets, transmog and toys and pets, live quest items, heirlooms, profession tools, consumables, kept disenchantables, and BoE and Warbound unless opted in). A sale that fails stops the run and lists what is left with the
reason, instead of retrying. Consumables compete one stack per buff slot: food, drink, flask, battle and guardian elixirs, healing and mana and resource and protection potions, bandages, scrolls, weapon consumables, and utility. A Well Fed experience buff always wins its food slot first; otherwise the strongest number wins (item level, then your own primary stat, break ties), one full stack of it stays, and every loser sells, including any of the winner past that stack. Unrecognized items, one-of-a-kind effects (invisibility, water breathing, transforms, summons), quest items, and anything kept with `/vv protect` (name, shift-click, or itemID; commas ok) never sells — grays, old gear, expansion items, and delete-list leftovers included. With Maintain use macros on, the VV Food, VV Drink, VV Health, VV Mana and VV Bandage macros point at those same winners and update when bags change; `/vv use` prints the picks. The vendor visit shows a confirm list with Sell All and Cancel unless auto-sell is on, and a sale stopped by a failed click lists what is left with the reason. `/vv diag` prints each buff slot's winner with its numbers for bug reports, and a sale the client itself blocks is announced by name instead of failing silently.
When another junk-selling addon is loaded,
VocVendor warns once and pauses its own auto-sell; `/vv on` turns it
back on.
Repairs mirror the merchant frame's own buttons: guild bank
first when allowed, your gold otherwise, and only when you can pay.
Gear kept for disenchanting (uncommon, rare, or epic, for enchanters) opens a
click-to-disenchant window instead: one row per item, each click
disenchants that bag slot, and the list tracks the bags until empty. Dead items from checked expansions that the vendor refuses (completed-quest leftovers, artifact-power tokens) open a click-to-delete list instead: one row per item, each click asks once and then deletes that bag slot, and deletions are always announced. Expansions and dead items are Retail-only; the Forever client has no expansions. Moving items between bank and bags stays in VocWarbank (/vw Empty and Deposit); this addon only clears bags; moving between bank and bags stays in VocWarbank (/vw Empty and Deposit).

## What's inside

- `main.lua`: the whole addon: the junk definition, auto-sell, auto-repair, the Sell Junk hook, the merchant search box, the disenchant and delete windows, consumable keep-winner-sell-rest, use macros, settings, slash
- `VocVendor.toc` / `VocVendor_Camelot.toc`: metadata for Retail and the Forever client
- `tests/run.lua`: stub-harness regression tests, no WoW client needed

## Tests

```
lua tests/run.lua
luacheck .
```

## License

MIT

---

Part of the Voc family: tiny addons that do one job.
[wow.vocino.com](https://wow.vocino.com) ·
[VocWarbank](https://github.com/vocino/vocwarbank) ·
[VocGear](https://github.com/vocino/vocgear) ·
[VocXP](https://github.com/vocino/vocxp) ·
[VocVendor](https://github.com/vocino/vocvendor) ·
[VocSpeak](https://github.com/vocino/vocspeak)
