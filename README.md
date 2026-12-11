<img src="assets/icon.svg" width="64" height="64" alt="">

# arpg-copilot

An MCP server for planning, testing and exporting Path of Exile 2 builds with Path of Building.

## Build a Leap Slam starter

Ask a connected MCP client “I want a tanky Leap Slam starter.” The copilot
offers a mace and shield or a two-handed mace, shows the build brief, and waits
for your go-ahead. It supports Warrior/Titan at levels 65–85 on PoB's 0.5.5
game data. The default is a level 70 character with a balanced defense and
damage allocation, ordinary rares, and the campaign rewards collected.

1. Install Bun, Git, and LuaJIT. On Linux or macOS, setup can build PoB's
   `lua-utf8` module locally using a C compiler, LuaJIT headers, `pkg-config`,
   and `curl`. A LuaJIT installation that already has this module can use it directly.
2. Run `bun install --frozen-lockfile` and `bun run setup:pob` from this checkout.
3. Configure the MCP client to launch `bun` with the absolute path to
   `src/server.js` as its argument over stdio.
4. Copy the generated XML into your PoB 2 Builds folder, or paste the returned
   code into **Import/Export Build → Build Sharing** and choose **Import**.
   In the same conversation, ask “give me more defense” to generate a revision
   with measured tradeoffs.

**Try the examples.** Copy either XML into your PoB 2 Builds folder and open
it from the build list. The Notes tab contains the rotation, gear assumptions,
passive choices and measured support comparison.
[Starter](examples/leap-slam-starter.xml) · [Defensive revision](examples/leap-slam-defense.xml)

`bun run demo` runs a scripted player conversation through the stdio MCP,
checks approval and revision behavior, and writes both XML builds to
`.cache/demo/`. PoB recalculates Heavy Swing and Rapid Attacks II on identical
gear and passives against the same enemy. It reloads the selected XML and
checks the passive allocations, attribute choices, equipment, gem groups,
main skill, resource requirements and calculated stats.

### Build tools

`draft_build` collects choices and returns a versioned brief.
`approve_build` records the player's go-ahead for that version.
`generate_build` returns the import code, assumptions, support comparison and
verification. Local XML copies are saved under `.cache/builds/<buildId>/`.
`revise_build` opens a new brief based on the generated build. The resulting
export reports how many regular and ascendancy points the player would need
to refund to switch.
Build IDs and prior versions are available for the lifetime of the stdio session.
Exported codes and XML can be opened independently.

### Optimize the build you are playing

Ask “Can you squeeze more damage out of my Leap Slam? Keep my defenses and
my slam radius. I can refund two points.” Start from a generated build in the
conversation, or paste a PoB 2 Build Sharing code or exported XML. Player
imports currently support level 65–85 Warrior/Titans on the 0.5 passive tree
with Leap Slam selected, a mace and shield or a single two-handed mace, and
a single active weapon set. The calculator uses the player's gear, gems and
encounter settings.

1. For a pasted build, call `import_build` with `importCode` or `xml`.
   The response includes the measured source build, its ID and version.
2. Call `optimize_build` with that ID, version and the player's constraints.
   The search tries a replacement in one occupied Leap Slam support socket,
   connected passive reroutes, and combinations. A replacement support must
   be obtainable at the source socket's tier or lower. The search keeps the
   character level, items, encounter and point budget fixed.
3. Show the exact nodes and sockets, initial-hit DPS, average hit, slam
   radius, defenses and resource shortfall. If the player accepts, call
   `apply_optimization` with the source ID, version and displayed
   `proposalId`. PoB reloads that proposal before the server returns the
   revision's XML and Build Sharing code. The source remains available via
   `generate_build` with its original version.

`preserveDefense` defaults to true. Use `maxPassiveRefunds` (0–4),
`allowSupportSwap`, or numeric limits such as `minRadiusMetres`,
`minAverageHit`, `minPhysicalMaxHit`, `minBlockChance`,
`maxManaShortfallPerSecond` and `minDpsGainPercent` to express the player's
tradeoffs. To preserve the current radius, use the source's measured radius
as the floor. Damage counts repeated initial hits and excludes aftershocks
and utility damage. A `no_upgrade` response reports the bounds and candidates
tried. Changing constraints supersedes the old proposal and requires a fresh
go-ahead.

For the level 70 balanced shield starter, a 2.9 m radius floor yields a
one-point edit. Refund **Area of Effect** (17517) and take **Attack Area
Damage and Area** (19674). PoB measures 3,618 → 3,688 hit DPS with the
original links, 2.9 m radius, 36% block and 3,583 physical maximum hit.

`bun run demo:optimize` exercises preview, approval, export and re-import
over the stdio MCP for both weapon setups and a customized player import.

## Early-maps benchmark

The reference is MMO Gaming Guy's actual level 70 Titan entering a Tier 1
waystone on Dawn of the Hunt (PoE 2 0.2). His Leap Slam clears packs, and
Rolling Slam handles tougher enemies. The archived PoB 2 v0.6.0 engine
reproduces the creator's saved 5,607 hit DPS and 149 life per use before
the benchmark sets up the map encounter.
[Tier 1 footage](https://www.youtube.com/watch?v=juj-MUoqp8g&t=34s) ·
[Creator's PoB](https://maxroll.gg/poe2/pob/4legc00k) ·
[Exact source and revision](benchmarks/early-maps/reference.json)

Run `bun run setup:benchmark` once to download the creator's public build,
verify its SHA-256 against the reference, and cache it locally. Then run
`bun run benchmark` to generate the challenger and print its XML path.
The MCP tool `compare_published_starter({})` runs the same comparison and
returns the import code, XML paths and measurements. Both paths work offline
after setup. The source XML and comparison outputs live under `.cache/benchmarks/`.
Use PoB 2 v0.6.0 to reproduce the historical figures.
[Archived release](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/releases/tag/v0.6.0)

| Leap Slam hit DPS | Published tree | Battle Fever challenger |
| --- | ---: | ---: |
| Normal level 65 enemy, Momentum and Clash active | 16,211 | 16,670 |
| Same enemy, follow-up with both conditions off | 6,544 | 6,729 |
| Opening leap, level 65 enemy with 75% fire resistance | 14,196 | 14,741 |
| Creator’s original saved encounter | 5,607 | 5,806 |

The opener assumes at least two metres of travel during Leap Slam and a
higher remaining life percentage on the target. Blood Magic spends life as
the Warrior leaps. The figures measure the initial hit at PoB's attack rate.
Herald of Ash clear, aftershocks and time to finish a map are outside this
measurement. [Creator's explanation](https://www.youtube.com/watch?v=juj-MUoqp8g&t=910s)

Four regular points move from three Area Damage nodes and one Melee Damage
node to Battle Fever and three Physical Damage nodes. Attack rate rises from
0.631 to 0.652 per second. Against the normal target, average opening hit
falls from 25,686 to 25,568. Each jump costs 149 life. At full attack speed
life expenditure rises from 94.0 to 97.2 per second, within PoB's modeled
on-hit, regeneration and leech recovery. Both versions have a 4.1 m slam
radius, 2,243 life and the same equipment, jewels, gem links, 92 regular
points and four Titan points.

The runner tests ordinary support substitutions and connected passive
routes. It ranks the routes by the smallest DPS gain across the three
level-65 scenarios. The Burning Strikes route wins the normal opener by 3.75%
but loses 2.76% against 75% fire resistance. Battle Fever wins all three
scenarios and the creator's saved configuration. A native re-import verifies
the selected export, including all seven gem groups and the point budget.

Both normalized exports use the natural level of one for the auxiliary
Persistence support. The source recorded level three with the same duration
and cost multipliers. The historical headless runner reapplies saved attribute
choices and orders mana calculation before Blood Magic converts the cost to
life. These steps make the old release reproduce the source across processes.

## PoE 2 gem search MCP

Install dependencies with `bun install`. Configure your MCP client to launch
`bun run start` over stdio from this directory, or give it `bun` as the command
and the absolute path to `src/server.js` as its argument.

- Call `search_gems` with `{"query":"travel slam","kind":"skill"}` to see gem
  IDs, tags, tiers, and weapon requirements from the PoB 2 catalog pinned at startup.
- Call `get_gem_details` with `{"name":"Brink II"}` to read its description,
  effects, and any documented interactions from the live PoE 2 Wiki. Results
  include a link and a wiki revision. The wiki can reflect a different patch
  from the pinned catalog.

### Updating the Path of Building data

The generator uses a shallow Git submodule at `vendor/pob`. Gem search reads
the pinned Git blob locally when available and otherwise downloads the same
file from GitHub. After setup, both build generation and catalog search work
offline. Wiki details use the live wiki.

To update, check out the candidate PoB commit in `vendor/pob`, update the SHA
in `src/pob-source.js`, and stage the submodule pointer with the source change.
Compare the exported tree and gems, update the planner for the target patch,
and run the demo before publishing the new pin.
[Path of Building 2 Community](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2)
