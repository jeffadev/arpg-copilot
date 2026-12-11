-- Private worker. JS supplies only a server-held, generated or validated XML.
local moduleDir, sourcePath, settings, mode = unpack(arg)
print = function(...) io.stderr:write(table.concat({...}, "\t"), "\n") end
local json = require("dkjson")
local options = assert(json.decode(settings))
local limits = {
    maxPassiveRefunds = options.maxPassiveRefunds or 4, maxSupportSwaps = options.allowSupportSwap == false and 0 or 1,
    combinationSupportBranches = 2, refundBranchesPerLength = 5, allocationRoutesPerLength = 10,
    fullyCheckedRoutesPerBranch = 6,
}
assert(limits.maxPassiveRefunds >= 0 and limits.maxPassiveRefunds <= 4
    and limits.maxPassiveRefunds == math.floor(limits.maxPassiveRefunds), "Expected 0–4 passive refunds")
dofile(moduleDir .. "/headless.lua")
local supports = dofile(moduleDir .. "/benchmark-supports.lua")
local passives = dofile(moduleDir .. "/benchmark-passives.lua")
local file = assert(io.open(sourcePath, "rb"))
local source = file:read("*a")
file:close()
dofile(moduleDir .. "/local-only.lua")

local function recalculate()
    build.configTab:BuildModList()
    wipeGlobalCache()
    build.calcsTab:BuildOutput()
    assert(not launch.promptMsg, launch.promptMsg)
end

local function import(xml)
    loadBuildFromXML(xml, "Leap Slam optimization")
    assert(not launch.promptMsg, launch.promptMsg)
    recalculate()
end

local function section(saver, tag)
    local xml = {elem = tag}
    saver:Save(xml)
    return xml
end
local compose = function(node) return assert(common.xml.ComposeXML(node)) end

local function savedSkills()
    local skills = section(build.skillsTab, "Skills")
    local function byContent(a, b) return compose(a) < compose(b) end
    -- Stat-set/minion lookup tables are maps. Socket and group order is significant.
    for _, set in ipairs(skills) do
        for _, group in ipairs(set) do
            for _, gem in ipairs(group) do
                for _, lookup in ipairs(gem) do table.sort(lookup, byContent) end
                table.sort(gem, byContent)
            end
        end
    end
    return skills
end

local function trees(ignoreActiveIds)
    local tree = section(build.treeTab, "Tree")
    for index, spec in ipairs(tree) do
        local mask = ignoreActiveIds and index == build.treeTab.activeSpec
        if mask then spec.attrib.nodes = nil end
        for _, child in ipairs(spec) do
            if mask and child.elem == "URL" then child[1] = "" end
            if child.elem == "Notes" then
                table.sort(child, function(a, b) return a.attrib.nodeId < b.attrib.nodeId end)
            end
        end
    end
    return compose(tree)
end

local function validate()
    local spec, env = build.spec, build.calcsTab.mainEnv
    assert(spec.treeVersion == "0_5" and spec.curClassName == "Warrior" and spec.curAscendClassName == "Titan"
        and build.characterLevel >= 65 and build.characterLevel <= 85, "Expected a level 65–85 Warrior/Titan on the 0.5 tree")
    local hand, off = env.player.weaponData1.type, env.player.itemList["Weapon 2"]
    assert((hand == "One Hand Mace" and off and off.type == "Shield") or (hand == "Two Hand Mace" and not off),
        "Expected an equipped one-handed mace and shield or a two-handed mace")
    local err = supports.constraint(build)
    assert(not err, err)
    for _, node in pairs(spec.allocNodes) do
        assert(node.connectedToStart or node.isFreeAllocate or #node.intuitiveLeapLikesAffecting > 0,
            "Disconnected allocated passive " .. node.id)
    end
end

local function metrics(out)
    local result = supports.resources(out)
    result.dps, result.averageHit, result.attacksPerSecond = out.TotalDPS, out.AverageDamage, out.Speed
    result.radiusMetres = assert(out.AreaOfEffectRadiusMetres, "Missing initial-hit Leap Slam radius")
    result.physicalMaxHit, result.blockChance = out.PhysicalMaximumHitTaken, out.BlockChance
    result.armour, result.life = out.Armour, out.Life
    result.fireResistance, result.coldResistance = out.FireResist, out.ColdResist
    result.lightningResistance, result.chaosResistance = out.LightningResist, out.ChaosResist
    result.evasion, result.energyShield, result.lifeRegen = out.Evasion or 0, out.EnergyShield or 0, out.LifeRegenRecovery or 0
    return result
end

local function gemSummary(gem)
    return {name = gem.nameSpec, level = gem.level, tier = gem.gemData and gem.gemData.Tier,
        quality = gem.quality, enabled = gem.enabled, id = gem.gemId}
end

local function buildSummary()
    local result = {allocatedNodeIds = {}, ascendancyNodeIds = {}, notables = {}, skills = {}}
    for id, node in pairsSortByKey(build.spec.allocNodes) do
        table.insert(result.allocatedNodeIds, id)
        if node.ascendancyName and node.type ~= "AscendClassStart" then table.insert(result.ascendancyNodeIds, id) end
        if node.type == "Notable" then
            table.insert(result.notables, {id = id, name = node.dn, reason = table.concat(node.sd, ". ")})
        end
    end
    for _, group in ipairs(build.skillsTab.socketGroupList) do
        if not group.source and group.gemList[1] then
            local summary = gemSummary(group.gemList[1])
            summary.enabled = summary.enabled and group.enabled
            summary.supports = {}
            for i = 2, #group.gemList do table.insert(summary.supports, gemSummary(group.gemList[i])) end
            table.insert(result.skills, summary)
        end
    end
    return result
end

local function checks()
    local out = build.calcsTab.mainEnv.player.output
    local result = {ok = true, attributes = {}, manaCost = out.ManaCost,
        spirit = {available = out.Spirit, reserved = out.SpiritReserved, remaining = out.SpiritUnreserved}}
    for _, attr in ipairs({"Str", "Dex", "Int"}) do
        result.attributes[attr] = {available = out[attr], required = out["Req" .. attr] or 0}
    end
    return result
end

import(source)
validate()
local baseline = metrics(build.calcsTab.mainEnv.player.output)
local points = {build.spec:CountAllocNodes()}
local verification = {reimported = true, regularPoints = points[1], ascendancyPoints = points[2],
    skillGroups = #build.skillsTab.socketGroupList}
if mode == "verify" then
    io.write(json.encode({metrics = baseline, nextBuild = buildSummary(), checks = checks(), verification = verification}))
    return
end

local level, mainGroup, baseTree = build.characterLevel, build.mainSocketGroup, {}
local baseGems = {}
local originalNotes = build.notesTab.controls.edit.buf
local originalItems = compose(section(build.itemsTab, "Items"))
local originalConfig = compose(section(build.configTab, "Config"))
local originalSkills = savedSkills()
local originalTreeSettings = trees(true)
for id in pairs(build.spec.allocNodes) do baseTree[id] = true end
for i, gem in ipairs(build.skillsTab.socketGroupList[mainGroup].gemList) do
    baseGems[i] = gemSummary(gem)
end

local search = {bounded = true, limits = limits, supportCandidates = 0, passiveCandidates = 0,
    combinationCandidates = 0, eligibleCandidates = 0, routeScreenings = 0, fullyCheckedRoutes = 0,
    preservedDefenseMetrics = {}, absoluteFloors = {},
    objective = "Repeated initial Leap Slam hit DPS with the source encounter, excluding aftershocks and utility damage.",
    supportScope = "One occupied, enabled, unannotated and uncorrupted catalog support of equal or lower tier.",
    passiveScope = "One shared branch refund of measured damage, area or defense nodes funds a connected route of equal length."}
local defense = {"physicalMaxHit", "blockChance", "life", "armour", "fireResistance", "coldResistance",
    "lightningResistance", "chaosResistance", "evasion", "energyShield", "lifeRegen"}
local floors = search.absoluteFloors
if options.preserveDefense ~= false then
    for _, stat in ipairs(defense) do
        floors[stat] = baseline[stat]
        table.insert(search.preservedDefenseMetrics, stat)
    end
end
for key, stat in pairs({minPhysicalMaxHit = "physicalMaxHit", minBlockChance = "blockChance",
    minLife = "life", minArmour = "armour", minRadiusMetres = "radiusMetres", minAverageHit = "averageHit"}) do
    if options[key] then floors[stat] = math.max(floors[stat] or 0, options[key]) end
end
search.maxManaShortfallPerSecond = options.maxManaShortfallPerSecond
search.minDpsGainPercent = options.minDpsGainPercent or 0

local function meetsFloors(stats)
    for key, floor in pairs(floors) do
        if stats[key] + 0.000001 < floor then return false end
    end
    return not options.maxManaShortfallPerSecond or
        stats.manaShortfallPerSecond <= options.maxManaShortfallPerSecond + 0.000001
end
local function qualifies(stats)
    return stats.dps > baseline.dps * (1 + 1e-9) and meetsFloors(stats)
        and (stats.dps / baseline.dps - 1) * 100 + 1e-9 >= search.minDpsGainPercent
end

-- Use deterministic tie breakers in each bounded shortlist. Native calculation
-- results can differ in the last few floating-point digits across imports.
local function ranked(a, b)
    if a.floors ~= b.floors then return a.floors end
    if a.score ~= b.score then return a.score > b.score end
    return a.order < b.order
end
local function shortlist(list, limit, candidate)
    if #list == limit and not ranked(candidate, list[#list]) then return false end
    list[#list + 1] = candidate
    table.sort(list, ranked)
    if #list > limit then table.remove(list) end
    return true
end
local function rank(stats, order)
    return {score = math.floor(stats.dps * 1e6 + 0.5), order = order, floors = meetsFloors(stats)}
end

local best, branches = nil, {}
local function consider(stats, socket)
    if qualifies(stats) then
        search.eligibleCandidates = search.eligibleCandidates + 1
        if not best or stats.dps > best.stats.dps * (1 + 1e-9) then
            best = {stats = stats, xml = assert(build:SaveDB("Leap Slam optimization")), socket = socket}
        end
    end
end
if limits.maxSupportSwaps > 0 then
    local order = 0
    local swaps = supports.challenge(build, recalculate, function(_, socket)
        order = order + 1
        local stats = metrics(build.calcsTab.mainEnv.player.output)
        consider(stats, socket)
        if limits.maxPassiveRefunds > 0 then
            local branch = rank(stats, order)
            if shortlist(branches, limits.combinationSupportBranches, branch) then
                branch.xml = assert(build:SaveDB("Leap Slam optimization"))
                branch.socket = socket
            end
        end
        -- The callback captured eligible candidates. Restore the source sockets.
        return false, "Captured for optimization"
    end, function(old, inCatalog)
        -- Keep links whose clearing or utility contribution the hit comparison
        -- cannot value, and leave player-annotated gems in their sockets.
        return inCatalog and not old.corrupted and (not old.note or old.note == "")
    end)
    assert(swaps.status ~= "unsupported", swaps.reason)
    search.supportCandidates = swaps.evaluated
    search.supportCatalog = swaps.catalog
    local attempted = 0
    for _, count in pairs(swaps.rejected) do attempted = attempted + count end
    search.supportAttempts = attempted
end

local function editable(node)
    return (node.type == "Normal" or node.type == "Notable") and not node.ascendancyName and not node.isAttribute
        and not node.isGrantedPassive and not node.isFreeAllocate and not node.isMultipleChoiceOption
        and not node.isMultipleChoice and not node.containJewelSocket and not node.unlockConstraint
        and not node.conqueredBy and #node.intuitiveLeapLikesAffecting == 0 and (node.allocMode or 0) == 0
        and not build.spec.hashOverrides[node.id]
end

-- Never fund an initial-hit gain by removing aftershock chance, stun utility,
-- flask recovery, or other mechanics outside our measurements. Nothing stops
-- an added node from granting a secondary benefit alongside its measured hit.
local measuredIncreases = {
    ["Damage"] = true, ["Damage with Two Handed Weapons"] = true, ["Damage with One Handed Weapons"] = true,
    ["Attack Speed"] = true, ["Skill Speed"] = true, ["Accuracy Rating"] = true, ["Armour"] = true,
    ["Evasion Rating"] = true, ["Block chance"] = true, ["maximum Life"] = true, ["maximum Energy Shield"] = true,
    ["Life Regeneration rate"] = true,
}
local function refundable(node)
    if #node.sd == 0 then return false end
    for _, line in ipairs(node.sd) do
        if not passives.isHitOrAreaModifier(line) and not measuredIncreases[line:match("^%d+%% increased (.+)$")]
            and not line:match("^%d+%% increased Damage per %d+%% Chance to Block$")
            and not line:match("^Gain Armour equal to %d+%% of total Strength Requirements of Equipped Boots, Gloves and Helmet$") then
            return false
        end
    end
    return true
end
local function movable(nodes, refund)
    local set = {}
    for _, node in ipairs(nodes) do
        if not editable(node) or (refund and not refundable(node)) then return end
        set[node] = true
    end
    return set
end

-- Rank both halves of an exchange with the native calculator, then measure
-- complete price-matched swaps. A refund is one node and all its dependencies.
-- An allocation is PoB's own connected path from one surviving shared root.
local function routes(branch)
    import(branch.xml)
    local calc = build.calcsTab:GetMiscCalculator()
    local refunds, additions = {}, {}
    for size = 1, limits.maxPassiveRefunds do refunds[size], additions[size] = {}, {} end
    for _, node in pairsSortByKey(build.spec.nodes) do
        local list = node.alloc and node.depends or node.path
        local size = list and #list or 0
        local root = node.pathRoot
        if size > 0 and size <= limits.maxPassiveRefunds and editable(node)
            and (node.alloc or (root and root.alloc and (root.allocMode or 0) == 0 and not root.ascendancyName)) then
            local set = movable(list, node.alloc)
            if set then
                local stats = metrics(calc(node.alloc and {removeNodes = set} or {addNodes = set}, false))
                search.routeScreenings = search.routeScreenings + 1
                local row = rank(stats, node.id)
                row.node, row.set, row.root = node, set, root
                if node.alloc then shortlist(refunds[size], limits.refundBranchesPerLength, row)
                else shortlist(additions[size], limits.allocationRoutesPerLength, row) end
            end
        end
    end
    local finalists, order = {}, 0
    for size = 1, limits.maxPassiveRefunds do
        for _, add in ipairs(additions[size]) do
            for _, refund in ipairs(refunds[size]) do
                if not refund.set[add.root] then
                    order = order + 1
                    local out = calc({removeNodes = refund.set, addNodes = add.set}, false)
                    local stats = metrics(out)
                    local key = branch.socket and "combinationCandidates" or "passiveCandidates"
                    search[key] = search[key] + 1
                    if qualifies(stats) and (not best or stats.dps > best.stats.dps * (1 + 1e-9)) then
                        local row = rank(stats, order)
                        row.refundId, row.addId, row.pathIds = refund.node.id, add.node.id, {}
                        row.removedIds = {}
                        for n in pairs(refund.set) do row.removedIds[n.id] = true end
                        for _, n in ipairs(add.node.path) do table.insert(row.pathIds, n.id) end
                        shortlist(finalists, limits.fullyCheckedRoutesPerBranch, row)
                    end
                end
            end
        end
    end
    return finalists
end

local function sameBudget()
    for i, count in ipairs({build.spec:CountAllocNodes()}) do if count ~= points[i] then return false end end
    return true
end
local function install(row)
    local spec = build.spec
    spec:DeallocNode(spec.nodes[row.refundId])
    local path, expected = {}, {}
    for _, id in ipairs(row.pathIds) do
        path[#path + 1] = spec.nodes[id]
        expected[id] = true
    end
    spec.allocMode = 0
    spec:AllocNode(spec.nodes[row.addId], path)
    if not sameBudget() then return false end
    for id in pairs(baseTree) do
        if (spec.allocNodes[id] == nil) ~= (row.removedIds[id] == true) then return false end
    end
    for id in pairs(expected) do
        if not spec.allocNodes[id] or not spec.allocNodes[id].connectedToStart then return false end
    end
    recalculate()
    return not supports.constraint(build)
end

if limits.maxPassiveRefunds > 0 then
    table.insert(branches, 1, {xml = source})
    for _, branch in ipairs(branches) do
        local finalists = routes(branch)
        for _, row in ipairs(finalists) do
            import(branch.xml)
            search.fullyCheckedRoutes = search.fullyCheckedRoutes + 1
            if install(row) then
                consider(metrics(build.calcsTab.mainEnv.player.output), branch.socket)
            end
        end
    end
end

local changes = {addedNodes = {}, removedNodes = {}, gems = {}}
if not best then
    io.write(json.encode({status = "no_upgrade", baseline = baseline, search = search, changes = changes,
        reason = "No measured improvement met the constraints in the bounded search."}))
    return
end

import(best.xml)
validate()
local spec = build.spec
local function nodeRow(id)
    local n = spec.nodes[id]
    return {id = id, name = n.dn, stats = n.sd}
end
for id in pairsSortByKey(baseTree) do
    if not spec.allocNodes[id] then table.insert(changes.removedNodes, nodeRow(id)) end
end
for id in pairsSortByKey(spec.allocNodes) do
    if not baseTree[id] then table.insert(changes.addedNodes, nodeRow(id)) end
end
assert(#changes.removedNodes == #changes.addedNodes and #changes.removedNodes <= limits.maxPassiveRefunds)
local function maskChangedGem(xml)
    if best.socket then
        for _, skillSet in ipairs(xml) do
            if skillSet.attrib.id == xml.attrib.activeSkillSet then
                assert(skillSet[mainGroup][best.socket].elem == "Gem")
                skillSet[mainGroup][best.socket] = {elem = "ChangedSupport"}
            end
        end
    end
    return compose(xml)
end
if best.socket then
    local old = baseGems[best.socket]
    local gem = gemSummary(build.skillsTab.socketGroupList[mainGroup].gemList[best.socket])
    assert(old.id ~= gem.id and gem.tier <= old.tier and gem.level == 1 and gem.quality == 0)
    changes.gems[1] = {group = mainGroup, socket = best.socket, from = old.name, to = gem.name,
        fromId = old.id, toId = gem.id, fromTier = old.tier, toTier = gem.tier,
        fromQuality = old.quality, toQuality = gem.quality, fromLevel = old.level, toLevel = gem.level}
end
assert(maskChangedGem(originalSkills) == maskChangedGem(savedSkills()), "Unreported change to gems or skill sets")
local candidate = metrics(build.calcsTab.mainEnv.player.output)
local written = {"Leap Slam optimization | PoE 2 0.5.5", search.objective,
    string.format("%.2f initial-hit DPS, %.2f average hit, %.3f attacks per second and %.1f metre radius.",
        candidate.dps, candidate.averageHit, candidate.attacksPerSecond, candidate.radiusMetres),
    string.format("%.0f life, %.0f armour, %.0f physical maximum hit and %.1f%% block.",
        candidate.life, candidate.armour, candidate.physicalMaxHit, candidate.blockChance),
    string.format("Each leap costs %.1f mana with a continuous shortfall of %.1f mana per second. Each leap costs %.1f life with a shortfall of %.1f life per second.",
        candidate.manaCost, candidate.manaShortfallPerSecond, candidate.lifeCost, candidate.lifeShortfallPerSecond)}
for _, node in ipairs(changes.removedNodes) do written[#written + 1] = string.format("Refund %s (%d)", node.name, node.id) end
for _, node in ipairs(changes.addedNodes) do written[#written + 1] = string.format("Allocate %s (%d)", node.name, node.id) end
for _, gem in ipairs(changes.gems) do written[#written + 1] = string.format("Replace %s with %s in Leap Slam socket %d", gem.from, gem.to, gem.socket) end
if originalNotes ~= "" then written[#written + 1] = "\nSource revision notes (before these edits)\n" .. originalNotes end
local newNotes = table.concat(written, "\n")
build.notesTab.controls.edit:SetText(newNotes)
local tree = trees(false)
local skills = compose(savedSkills())
local xml = assert(build:SaveDB("Leap Slam optimization"))
import(xml)
validate()
assert(build.characterLevel == level and build.mainSocketGroup == mainGroup and sameBudget(), "Changed character or point budget")
assert(compose(section(build.itemsTab, "Items")) == originalItems, "Changed equipment")
assert(compose(section(build.configTab, "Config")) == originalConfig, "Changed encounter")
assert(compose(savedSkills()) == skills and trees(false) == tree,
    "Tree or gems changed on reimport")
assert(trees(true) == originalTreeSettings, "Changed a jewel, special passive selection, tree note or inactive spec")
assert(build.notesTab.controls.edit.buf == newNotes, "Notes changed on reimport")
local verified = metrics(build.calcsTab.mainEnv.player.output)
local delta = {}
for name, value in pairs(verified) do
    assert(math.abs(value - best.stats[name]) <= 1e-7 * math.max(1, math.abs(value)), name .. " changed on reimport")
    delta[name] = value - baseline[name]
end
assert(qualifies(verified), "Reimported build misses the requested floors")
local tradeoffs = {}
local function checkLoss(key, higherIsBetter)
    if (higherIsBetter and delta[key] < -0.000001) or (not higherIsBetter and delta[key] > 0.000001) then
        table.insert(tradeoffs, {metric = key, before = baseline[key], after = verified[key], delta = delta[key]})
    end
end
for _, key in ipairs({"averageHit", "radiusMetres", "attacksPerSecond", "manaUnreserved", "lifeUnreserved", "spiritUnreserved"}) do checkLoss(key, true) end
for _, key in ipairs(defense) do checkLoss(key, true) end
for _, key in ipairs({"manaCost", "lifeCost", "manaShortfallPerSecond", "lifeShortfallPerSecond"}) do checkLoss(key, false) end
verification.sameEquipment, verification.sameEncounter, verification.samePointBudget = true, true, true
io.write(json.encode({status = "improved", baseline = baseline, candidate = verified, delta = delta, tradeoffs = tradeoffs,
    changes = changes, search = search, nextBuild = buildSummary(), checks = checks(), verification = verification, xml = xml}))
