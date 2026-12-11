local moduleDir, level, weapon, priority = unpack(arg)
local options = { level = assert(tonumber(level)), weapon = weapon, priority = priority }
-- PoB's diagnostics belong on stderr. stdout carries one result for the MCP.
print = function(...) io.stderr:write(table.concat({...}, "\t"), "\n") end
dofile(moduleDir .. "/headless.lua")
local json = require("dkjson")
local passives = dofile(moduleDir .. "/passives.lua")
local loadout = dofile(moduleDir .. "/loadout.lua")

local function recalculate()
    build.configTab:BuildModList()
    wipeGlobalCache()
    build.calcsTab:BuildOutput()
    assert(not launch.promptMsg, launch.promptMsg)
end

local function metrics()
    local env = build.calcsTab.mainEnv
    assert(env.player.mainSkill.activeEffect.grantedEffect.name == "Leap Slam", "PoB selected a different main skill")
    local out = env.player.output
    assert(out.TotalDPS and out.TotalDPS > 0, "Leap Slam could not deal damage with the selected loadout")
    local manaSpent = out.ManaCost * out.Speed
    local recovered = out.ManaRegenRecovery + (out.ManaLeechRateTotal or 0) + (out.ManaOnHitRate or 0)
    return {
        dps = out.TotalDPS, averageDamage = out.AverageDamage, averageHit = out.AverageDamage, attacksPerSecond = out.Speed,
        radiusMetres = out.AreaOfEffectRadiusMetres, manaCost = out.ManaCost,
        life = out.Life, armour = out.Armour, physicalMaxHit = out.PhysicalMaximumHitTaken,
        blockChance = out.BlockChance, fireResistance = out.FireResist,
        coldResistance = out.ColdResist, lightningResistance = out.LightningResist,
        manaSpentPerSecond = manaSpent, manaRecoveredPerSecond = recovered,
        manaShortfallPerSecond = math.max(0, manaSpent - recovered),
    }
end

local function section(saver, tag)
    local node = { elem = tag }
    saver:Save(node)
    return assert(common.xml.ComposeXML(node))
end

local function skillSnapshot()
    local groups = {}
    for _, group in ipairs(build.skillsTab.socketGroupList) do
        local gems = {}
        for _, gem in ipairs(group.gemList) do
            gems[#gems + 1] = {
                gem.gemData.gameId, gem.gemData.variantId, gem.level, gem.quality,
                gem.enabled, gem.count or 1, gem.enableGlobal1 == true, gem.enableGlobal2 == true,
            }
        end
        groups[#groups + 1] = {
            group.slot or "", group.source or "", group.enabled, group.set1 ~= false, group.set2 ~= false,
            group.includeInFullDPS == true, group.mainActiveSkill or 1, gems,
        }
    end
    return json.encode(groups)
end

newBuild()
assert(build.spec.treeVersion == "0_5", "The planner needs the PoE 2 0.5 tree")
build.spec:SelectClass(assert(build.spec.tree.classNameMap.Warrior))
build.characterLevel = options.level
build.characterLevelAutoMode = false
build.configTab.input.enemyIsBoss = "None"
build.configTab.input.enemyLevel = options.level
local tree = passives.apply(build, options)
recalculate()
local baseXML = assert(build:SaveDB("starter"))

local candidates = {}
local best, bestScore, fixedItems, fixedTree
local criterion = options.priority == "defense" and "averageDamage" or "dps"
for _, variant in ipairs({"impact", "tempo"}) do
    loadBuildFromXML(baseXML, "Leap Slam starter")
    assert(not launch.promptMsg, launch.promptMsg)
    local setup = loadout.apply(build, options, variant)
    recalculate()
    loadout.validate(build, options)
    local stats = metrics()
    local items = section(build.itemsTab, "Items")
    local spec = section(build.spec, "Spec")
    if fixedItems then
        assert(fixedItems == items and fixedTree == spec, "Support comparison changed equipment or passive allocation")
    else
        fixedItems, fixedTree = items, spec
    end
    local comparison = { variant = variant, support = setup.comparisonSupport, metrics = stats }
    table.insert(candidates, comparison)
    if not best or stats[criterion] > bestScore then
        bestScore = stats[criterion]
        best = {
            xml = assert(build:SaveDB("Leap Slam starter")), skills = skillSnapshot(),
            mainGroup = build.mainSocketGroup, setup = setup, comparison = comparison,
        }
    end
end

local scenario = string.format("One normal level %d enemy. DPS covers repeated initial Leap Slam hits. Additional aftershocks and the utility rotation are excluded. Mana figures exclude flasks and utility skills.", options.level)
local notes = {
    "Leap Slam starter | Warrior / Titan | PoE 2 0.5.5 data",
    "Level " .. level .. " | " .. weapon .. " | " .. priority .. " priority",
    "", "Playing the build",
}
for _, line in ipairs(best.setup.rationale) do table.insert(notes, line) end
table.insert(notes, "\nGear and campaign assumptions")
for _, line in ipairs(best.setup.assumptions) do table.insert(notes, line) end
for _, line in ipairs(tree.assumptions) do table.insert(notes, line) end
table.insert(notes, "\nPassive choices")
for _, node in ipairs(tree.notables) do table.insert(notes, node.name .. " — " .. node.reason) end
table.insert(notes, "\nSupport comparison on identical equipment and passives")
table.insert(notes, scenario)
for _, candidate in ipairs(candidates) do
    local stat = candidate.metrics
    table.insert(notes, string.format("%s gives %.0f hit DPS, %.0f average damage and %.2f attacks per second.",
        candidate.support, stat.dps, stat.averageDamage, stat.attacksPerSecond))
end
local chosenFor = criterion == "averageDamage" and "damage per landing" or "hit DPS"
table.insert(notes, "Selected " .. best.comparison.support .. " for the higher " .. chosenFor .. ".")
local shortfall = best.comparison.metrics.manaShortfallPerSecond
if shortfall > 0 then
    table.insert(notes, string.format("Continuous Leap Slam needs %.1f additional mana per second. Use the mana flask for bursts and mix in Mace Strike while mana recovers.", shortfall))
end
loadBuildFromXML(best.xml, "Leap Slam starter")
assert(not launch.promptMsg, launch.promptMsg)
build.notesTab.controls.edit:SetText(table.concat(notes, "\n"))
local exportXML = assert(build:SaveDB("Leap Slam starter"))

-- Use the same XML loader as the PoB desktop import screen.
loadBuildFromXML(exportXML, "Verified Leap Slam starter")
assert(not launch.promptMsg, launch.promptMsg)
recalculate()
assert(build.characterLevel == options.level, "Character level changed on import")
assert(section(build.spec, "Spec") == fixedTree, "Passive nodes or attribute choices changed on import")
assert(section(build.itemsTab, "Items") == fixedItems, "Equipment changed on import")
assert(skillSnapshot() == best.skills and build.mainSocketGroup == best.mainGroup,
    "Skill groups, gems or main skill changed on import")
local checks = loadout.validate(build, options)
local verified = metrics()
for stat, value in pairs(best.comparison.metrics) do
    assert(math.abs(verified[stat] - value) < 0.001, stat .. " changed on import")
end
io.write(json.encode({
    xml = exportXML,
    summary = {
        metrics = verified, passives = tree, loadout = best.setup, checks = checks,
        comparison = {
            options = candidates, selected = best.comparison.support, criterion = criterion,
            scenario = scenario,
        },
        verification = { reimported = true, passives = true, gems = true, equipment = true, metrics = true },
    },
}))
