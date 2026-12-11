local moduleDir, sourcePath, metadataJSON = unpack(arg)
-- Keep PoB startup diagnostics separate from the JSON result.
print = function(...) io.stderr:write(table.concat({...}, "\t"), "\n") end
local json = require("dkjson")
local reference = assert(json.decode(metadataJSON))
local archived = reference.pobRelease == "v0.6.0"
if archived then dofile(moduleDir .. "/archived-engine.lua")(moduleDir)
else dofile(moduleDir .. "/headless.lua") end
local supports = dofile(moduleDir .. "/benchmark-supports.lua")
local passives = dofile(moduleDir .. "/benchmark-passives.lua")
local file = assert(io.open(sourcePath, "rb"))
local source = file:read("*a")
file:close()

local function recalculate()
    build.configTab:BuildModList()
    wipeGlobalCache()
    build.calcsTab:BuildOutput()
    assert(not launch.promptMsg, launch.promptMsg)
end

local function import(xml, name)
    loadBuildFromXML(xml, name)
    if archived then
        -- The 0.6 loader can parse attribute choices before their stat lines.
        for id, node in pairs(build.spec.hashOverrides) do
            if node.isAttribute then
                build.spec.tree:ProcessStats(node)
                build.spec.tree:ProcessStats(build.spec.nodes[id])
            end
        end
    end
    recalculate()
end

local function metrics(out)
    local env = build.calcsTab.mainEnv
    assert(env.enemyLevel == reference.enemyLevel, "Enemy level changed")
    assert(env.player.mainSkill.activeEffect.grantedEffect.id == "LeapSlamPlayer", "Expected an active Leap Slam")
    out = out or env.player.output
    assert(out.TotalDPS > 0 and out.Speed > 0, "Expected positive Leap Slam hit DPS")
    local costs = supports.resources(out)
    return {
        dps = out.TotalDPS, averageHit = out.AverageDamage, attacksPerSecond = out.Speed,
        radiusMetres = assert(out.AreaOfEffectRadiusMetres), life = out.Life,
        physicalMaxHit = out.PhysicalMaximumHitTaken, armour = out.Armour, block = out.BlockChance,
        energyShield = out.EnergyShield or 0, lifeRegen = out.LifeRegenRecovery or 0, chaosRes = out.ChaosResist or 0,
        lifeCost = costs.lifeCost, lifeSpentPerSecond = costs.lifeSpentPerSecond,
        lifeRecoveredPerSecond = costs.lifeRecoveredPerSecond, lifeShortfallPerSecond = costs.lifeShortfallPerSecond,
        fireRes = out.FireResist, coldRes = out.ColdResist, lightningRes = out.LightningResist,
        manaCost = costs.manaCost, manaShortfallPerSecond = costs.manaShortfallPerSecond,
    }
end

local function section(saver, tag)
    local node = { elem = tag }
    saver:Save(node)
    if tag == "Config" then
        -- 0.6.0 writes the same named inputs and defaults in Lua hash order.
        for _, set in ipairs(node) do
            table.sort(set, function(a, b) return a.elem .. a.attrib.name < b.elem .. b.attrib.name end)
        end
    end
    return assert(common.xml.ComposeXML(node))
end

local function gemSetup()
    local groups = {}
    for _, group in ipairs(build.skillsTab.socketGroupList) do
        local gems = {}
        for _, gem in ipairs(group.gemList) do
            table.insert(gems, {name = gem.nameSpec, level = gem.level, quality = gem.quality, enabled = gem.enabled})
        end
        table.insert(groups, gems)
    end
    return groups
end

import(source, reference.title)
local raw = build.calcsTab.mainEnv.player.output
local publishedConfig = {elem = "Config"}
build.configTab:Save(publishedConfig)
assert(math.abs(raw.TotalDPS - reference.publishedDps) < 0.001 and raw.LifeCost == reference.publishedLifeCost, "Could not reproduce the published DPS and cost")
assert(not launch.promptMsg, launch.promptMsg)
assert(build.characterLevel == reference.characterLevel and build.spec.treeVersion == reference.treeVersion,
    "The source character level or passive tree differs from the documented benchmark")
-- The archived export recorded Persistence 3. Its level-one support has the
-- same duration and cost multipliers. Apply the legal level on both sides.
for _, group in ipairs(build.skillsTab.socketGroupList) do
    for _, gem in ipairs(group.gemList) do
        if gem.nameSpec == "Persistence" and gem.level == 3 and gem.gemData.naturalMaxLevel == 1 then
            gem.level = 1
            build.skillsTab:ProcessSocketGroup(group)
        end
    end
end
recalculate()
assert(math.abs(build.calcsTab.mainEnv.player.output.TotalDPS - raw.TotalDPS) < 0.001)
local config = build.configTab
local normal = { elem = "ConfigSet", attrib = { id = "1", title = "Early maps" } }
for key, value in pairs(config.input) do
    if key:match("^quest") or key == "conditionAtCloseRange" or key == "enemyDistance" then
        local entry = { name = key, [type(value)] = tostring(value) }
        table.insert(normal, { elem = "Input", attrib = entry })
    end
end
table.insert(normal, { elem = "Input", attrib = { name = "enemyIsBoss", string = "None" } })
table.insert(normal, { elem = "Input", attrib = { name = "enemyLevel", number = tostring(reference.enemyLevel) } })
config:Load({ elem = "Config", attrib = { activeConfigSet = "1" }, normal }, reference.title)
local function opener(on)
    build.configTab.input.clashCondition = on or nil
    build.configTab.input.momentumDamage = on or nil
    recalculate()
end
opener(true)
local index
for i, group in ipairs(build.skillsTab.socketGroupList) do
    local gem = group.gemList[1]
    if gem and gem.skillId == "LeapSlamPlayer" and group.enabled and not group.source then
        assert(not index, "Ambiguous Leap Slam groups")
        index = i
    end
end
build.mainSocketGroup = assert(index, "Missing enabled main Leap Slam gem")
build.calcsTab.input.skill_number = index
recalculate()

-- Load one canonical native save before comparing sections. PoB fills in defaults on first import.
import(assert(build:SaveDB(reference.title)), reference.title)
local baselineXML = assert(build:SaveDB(reference.title))
local expectedGems = gemSetup()
local pointBudget = {build.spec:CountAllocNodes()}
local items = section(build.itemsTab, "Items")
local encounter = section(build.configTab, "Config")
local baseline = metrics()
local function resistantOpener()
    -- Extra fire damage has encounter-dependent value. Measure the high
    -- resistance case on both trees without carrying it into either export.
    local saved = build.configTab.input.enemyFireResist
    build.configTab.input.enemyFireResist = 75
    recalculate()
    local result = metrics()
    build.configTab.input.enemyFireResist = saved
    recalculate()
    return result
end
local baselineResistant = resistantOpener()
opener(false)
local baselineFollowUp = metrics()
opener(true)
local function comparable(candidate)
    for _, stat in ipairs({"radiusMetres", "physicalMaxHit", "life", "armour", "block", "fireRes",
        "coldRes", "lightningRes", "chaosRes", "energyShield", "lifeRegen", "attacksPerSecond"}) do
        if candidate[stat] + 0.00001 < baseline[stat] then return false, stat .. " decreased" end
    end
    if candidate.lifeShortfallPerSecond > baseline.lifeShortfallPerSecond + 0.00001 or
        candidate.lifeCost > baseline.lifeCost + 0.00001 then return false, "increased life expenditure" end
    if candidate.manaShortfallPerSecond > baseline.manaShortfallPerSecond + 0.00001 then
        return false, "increased continuous mana shortfall"
    end
    return true
end
local search = supports.challenge(build, recalculate, function(_, _, oldName)
    for _, name in ipairs(reference.preserveSupports or {}) do
        if oldName == name then return false, "required for the published clearing mechanic" end
    end
    local ok, reason = comparable(metrics())
    if not ok then return false, reason end
    opener(false)
    local follow = metrics()
    opener(true)
    return follow.dps >= baselineFollowUp.dps, "lower follow-up hit DPS"
end)
assert(search.status ~= "unsupported", search.reason)
for _, change in ipairs(search.changes) do
    local socket = expectedGems[index][change.socket]
    assert(socket.name == change.from)
    socket.name, socket.level, socket.quality = change.to, 1, 0
end
-- Spending the same points on physical or extra fire damage can reverse the
-- result against resistant enemies. Keep the route with the largest minimum
-- DPS gain across the normal opener, follow-up and fire-resistant opener.
local supportXML = assert(build:SaveDB(reference.title))
local alternatives, best = {}, nil
for _, resist in ipairs({0, 75}) do
    import(supportXML, reference.title)
    build.configTab.input.enemyFireResist = resist
    recalculate()
    local edits = passives.challenge(build, recalculate, function(out) return comparable(metrics(out)) end)
    build.configTab.input.enemyFireResist = nil
    recalculate()
    local primary = metrics()
    local resistant = resistantOpener()
    opener(false)
    local follow = metrics()
    opener(true)
    local minimum = math.min(primary.dps / baseline.dps, follow.dps / baselineFollowUp.dps,
        resistant.dps / baselineResistant.dps) - 1
    table.insert(alternatives, {searchFireResistance = resist, openingDps = primary.dps,
        followUpDps = follow.dps, resistantDps = resistant.dps, minimumGain = minimum, passiveChanges = edits})
    local invalid = supports.constraint(build)
    if not invalid and comparable(primary) and (not best or minimum > best.minimum) then
        best = {xml = assert(build:SaveDB(reference.title)), edits = edits, minimum = minimum}
    end
end
assert(best, "No legal comparable passive route")
import(best.xml, reference.title)
local passiveChanges = best.edits
local function treeSnapshot()
    local spec, rows = build.spec, {}
    for _, node in pairsSortByKey(spec.allocNodes) do
        table.insert(rows, {node.id, node.allocMode or 0, node.dn, spec.jewels[node.id] or 0, spec.masterySelections[node.id] or 0})
    end
    return json.encode(rows)
end
local tree = treeSnapshot()
local candidate = metrics()
assert(comparable(candidate))
local candidateResistant = resistantOpener()
local invalid = supports.constraint(build)
assert(not invalid, invalid)
opener(false)
local followUp = metrics()
opener(true)
local written = string.format("%s\n%s\n\nNormal level %d enemy at close range. Leap Slam initial-hit DPS excludes secondary skills and aftershocks.\nOpening leap with Momentum and Clash active: %.1f to %.1f DPS.\nFollow-up with both conditions off: %.1f to %.1f DPS.\n%s", reference.title, reference.sourceUrl, reference.enemyLevel, baseline.dps, candidate.dps, baselineFollowUp.dps, followUp.dps, table.concat(search.candidateSupports or {}, " + "))
written = written .. string.format("\nOpening leap against 75%% fire resistance: %.1f to %.1f DPS.", baselineResistant.dps, candidateResistant.dps)
for _, swap in ipairs(passiveChanges) do
    for _, node in ipairs(swap.removed) do written = written .. "\nRefund " .. node.name .. " (" .. node.id .. ")" end
    for _, node in ipairs(swap.added) do written = written .. "\nAllocate " .. node.name .. " (" .. node.id .. ")" end
end
build.notesTab.controls.edit:SetText(written .. "\n\n" .. build.notesTab.controls.edit.buf)
local skillSetup = section(build.skillsTab, "Skills")
local candidateXML = assert(build:SaveDB("Early maps challenger"))
import(candidateXML, "Early maps challenger")
local reimportError = supports.constraint(build)
assert(not reimportError, reimportError)
assert(build.mainSocketGroup == index and build.characterLevel == reference.characterLevel)
assert(treeSnapshot() == tree, "Changed passive tree")
assert(section(build.itemsTab, "Items") == items, "Changed equipment")
assert(section(build.configTab, "Config") == encounter, "Changed encounter")
assert(section(build.skillsTab, "Skills") == skillSetup, "Gem setup changed during round trip")
-- Verify the selected links against the untouched reference as well as the
-- candidate's own save. A search cannot silently change an auxiliary group.
local actualGems = gemSetup()
assert(#actualGems == #expectedGems, "Changed the number of skill groups")
for i, gems in ipairs(expectedGems) do
    assert(#actualGems[i] == #gems, "Changed the number of occupied sockets")
    for j, gem in ipairs(gems) do
        for key, value in pairs(gem) do assert(actualGems[i][j][key] == value, "Unreported gem change") end
    end
end
for i, count in ipairs({build.spec:CountAllocNodes()}) do assert(pointBudget[i] == count, "Changed passive budget") end
local verified = metrics()
for key, value in pairs(candidate) do
    assert(math.abs(verified[key] - value) < 0.00001, key .. " changed during round trip")
end
build.configTab:Load(publishedConfig, reference.title)
recalculate()
local savedScenario = {baselineDps = reference.publishedDps, candidateDps = build.calcsTab.mainEnv.player.output.TotalDPS}
io.write(json.encode({baselineXML = baselineXML, candidateXML = candidateXML, baseline = baseline,
    candidate = verified, search = search, passiveChanges = passiveChanges, passiveAlternatives = alternatives,
    originalEncounter = savedScenario,
    followUp = {baseline = baselineFollowUp, candidate = followUp},
    verification = {reimported = true, sameEquipment = true, skillGroups = #actualGems,
        regularPoints = pointBudget[1], ascendancyPoints = pointBudget[2], jewelSockets = pointBudget[4]},
    fireResistantOpener = {enemyFireResistance = 75, baseline = baselineResistant, candidate = candidateResistant},
    improved = best.minimum > 0 and savedScenario.candidateDps > savedScenario.baselineDps + 0.001}))
