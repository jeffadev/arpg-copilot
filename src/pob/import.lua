local moduleDir, path = arg[1], arg[2]
local file = assert(io.open(path, "rb"))
local xml = file:read("*a")
file:close()
print = function(...) io.stderr:write(table.concat({...}, "\t"), "\n") end
dofile(moduleDir .. "/headless.lua")
local json = require("dkjson")
local supports = dofile(moduleDir .. "/benchmark-supports.lua")

local root = assert(common.xml.ParseXML(xml))[1]
local sections = {}
for _, node in ipairs(root) do sections[node.elem] = node end
local function entries(parent, tag)
    local list = {}
    for _, child in ipairs(parent) do
        if type(child) == "table" and child.elem == tag then list[#list+1] = child end
    end
    return list
end

local function byId(list, description)
    local result = {}
    for _, child in ipairs(list) do
        local id = tonumber(child.attrib.id)
        assert(id and id >= 1 and id <= 1000000 and id == math.floor(id), "Invalid " .. description .. " ID")
        assert(not result[id], "Ambiguous duplicate " .. description .. " ID")
        result[id] = child
    end
    return result
end

local function active(section, tag, selector)
    local sets = byId(entries(section, tag), tag)
    local id = tonumber(section.attrib[selector] or "1")
    return assert(sets[id], "The selected " .. tag .. " is missing"), id
end

local itemNodes = byId(entries(sections.Items, "Item"), "item")
local itemSet, itemSetId = active(sections.Items, "ItemSet", "activeItemSet")
local skillSet, skillSetId = active(sections.Skills, "SkillSet", "activeSkillSet")
local specId = tonumber(sections.Tree.attrib.activeSpec or "1")
local specs = entries(sections.Tree, "Spec")
assert(specs[specId], "The selected passive spec is missing")
local configId
if sections.Config and not sections.Config.empty then
    local config
    config, configId = active(sections.Config, "ConfigSet", "activeConfigSet")
end
local selected = tonumber(sections.Build.attrib.mainSkillIndex or sections.Build.attrib.mainSocketGroup or "1")
local savedGroups = {}
for _, group in ipairs(entries(skillSet, "Skill")) do
    if group.attrib.removed ~= "true" then savedGroups[#savedGroups+1] = group end
end
local group = savedGroups[selected]
local primary = group and entries(group, "Gem")[1]
assert(primary and not group.attrib.source and primary.attrib.skillId == "LeapSlamPlayer" and
    (group.attrib.enabled == "true" or group.attrib.active == "true") and primary.attrib.enabled ~= "false",
    "Select an enabled, socketed Leap Slam as the main skill in PoB's active skill set")
assert(tonumber(primary.attrib.count or "1") == 1, "The selected Leap Slam must have a skill count of one")
assert(group.attrib.set1 ~= "false" and itemSet.attrib.useSecondWeaponSet ~= "true",
    "Import supports Leap Slam on weapon set I; select that set in PoB")
assert((tonumber(group.attrib.mainActiveSkill or "1") == 1)
    and (tonumber(group.attrib.mainActiveSkillCalcs or "1") == 1),
    "Select the initial Leap Slam hit in both the main skill and the Calcs tab")
if sections.Calcs then
    for _, node in ipairs(entries(sections.Calcs, "Input")) do
        if node.attrib.name == "skill_number" then
            assert(tonumber(node.attrib.number) == selected,
                "Select the same Leap Slam group in the main skill selector and the Calcs tab")
        end
    end
end

-- Validate saved gem identity and levels before PoB can select the first
-- available variant, substitute a similarly named gem, or clamp its level.
for _, set in ipairs(entries(sections.Skills, "SkillSet")) do
    for _, saved in ipairs(entries(set, "Skill")) do
        for index, node in ipairs(entries(saved, "Gem")) do
            local g = node.attrib
            local variants = g.gemId and data.gemsByGameId[g.gemId]
            local gem = variants and variants[g.variantId]
            if not gem and variants and not g.variantId then
                local first = next(variants)
                if first and not next(variants, first) then gem = variants[first] end
            end
            local generated = saved.attrib.source and index == 1
            local effect = gem and gem.grantedEffect or (generated and not g.gemId and data.skills[g.skillId])
            assert(effect and (not g.skillId or effect.id == g.skillId),
                "Unknown or inconsistent gem/variant for " .. (g.nameSpec or "a socket") .. " in the 0.5 calculator")
            local level = tonumber(g.level)
            assert(effect.levels[level], "Unknown saved gem level for " .. effect.name)
            if not generated then
                local corruption = tonumber(g.corruptLevel) or 0
                assert(gem and (corruption == 0 or g.corrupted == "true" and math.abs(corruption) == 1),
                    "Invalid corruption on " .. effect.name)
                assert(level <= gem.naturalMaxLevel,
                    effect.name .. " exceeds its legal cut gem level")
            end
        end
    end
end

dofile(moduleDir .. "/local-only.lua")

loadBuildFromXML(xml, "Imported Leap Slam")
assert(not launch.promptMsg, launch.promptMsg)
assert(main.mode == "BUILD" and build.calcsTab and build.calcsTab.mainEnv, "The pinned calculator could not load this build")
build.configTab:BuildModList()
wipeGlobalCache()
build.calcsTab:BuildOutput()
assert(not launch.promptMsg, launch.promptMsg)
assert(build.spec.treeVersion == "0_5" and build.spec.curClassName == "Warrior" and build.spec.curAscendClassName == "Titan",
    "Import currently supports Warrior with the Titan ascendancy on tree 0_5")
assert(build.characterLevel == tonumber(sections.Build.attrib.level), "PoB auto-level changed the saved level; set the character level manually")
assert(build.treeTab.activeSpec == specId and build.itemsTab.activeItemSetId == itemSetId
    and build.skillsTab.activeSkillSetId == skillSetId and (not configId or build.configTab.activeConfigSetId == configId),
    "PoB changed an active tree, item, skill or encounter set while loading this build")

-- Unknown item bases and stale equipped item IDs can be silently discarded by PoB.
for id in pairs(itemNodes) do assert(build.itemsTab.items[id], "Unrecognized 0.5 item base at item ID " .. id) end
for _, set in ipairs(entries(sections.Items, "ItemSet")) do
    local occupied = {}
    for _, slot in ipairs(entries(set, "Slot")) do
        local name, id = slot.attrib.name, tonumber(slot.attrib.itemId)
        assert(name and not occupied[name], "Ambiguous duplicate equipped item slot")
        occupied[name] = true
        assert(id == 0 or itemNodes[id], "Missing equipped item for " .. name)
        if id ~= 0 then
            local actual = build.itemsTab.itemSets[tonumber(set.attrib.id)][name]
            assert(actual and actual.selItemId == id, "PoB could not equip the saved item in " .. name)
        end
    end
end
for i, spec in ipairs(specs) do
    local loaded = build.treeTab.specList[i]
    for id in spec.attrib.nodes:gmatch("%d+") do
        assert(loaded.allocNodes[tonumber(id)], "PoB discarded an unknown or disconnected allocated passive: " .. id)
    end
    for _, sockets in ipairs(entries(spec, "Sockets")) do
        for _, socket in ipairs(entries(sockets, "Socket")) do
            assert(loaded.jewels[tonumber(socket.attrib.nodeId)] == tonumber(socket.attrib.itemId)
                and itemNodes[tonumber(socket.attrib.itemId)], "PoB could not restore a socketed passive-tree jewel")
        end
    end
    for _, overrides in ipairs(entries(spec, "Overrides")) do
        for _, choices in ipairs(entries(overrides, "AttributeOverride")) do
            for key, attribute in pairs({strNodes = "Strength", dexNodes = "Dexterity", intNodes = "Intelligence"}) do
                for id in choices.attrib[key]:gmatch("%d+") do
                    local override = loaded.hashOverrides[tonumber(id)]
                    assert(override and override.isAttribute and override.dn == attribute,
                        "PoB could not restore the " .. attribute .. " override for passive " .. id)
                end
            end
        end
    end
    for set = 1, 2 do
        for _, assignment in ipairs(entries(spec, "WeaponSet" .. set)) do
            for id in assignment.attrib.nodes:gmatch("%d+") do
                local node = loaded.allocNodes[tonumber(id)]
                assert(node and node.allocMode == set, "PoB could not restore the weapon-set assignment for passive " .. id)
            end
        end
    end
end

local env = build.calcsTab.mainEnv
local out = env.player.output
local level = build.characterLevel
local used, ascendUsed, secondary, _, set1, set2 = build.spec:CountAllocNodes()
local points = level - 1 + build.maxWeaponSets + (out.ExtraPoints or 0)
assert(used - math.min(set1, set2) <= points and ascendUsed <= 8 and secondary == 0, "Passive allocation exceeds the level or ascendancy budget")
local weaponPoints = build.maxWeaponSets + (out.PassivePointsToWeaponSetPoints or 0)
assert(set1 <= weaponPoints and set2 <= weaponPoints, "Passive allocation exceeds the weapon set I or II point budget")
local mainGroup = build.skillsTab.socketGroupList[build.mainSocketGroup]
local mainSkill = env.player.mainSkill
assert(mainGroup and mainGroup.gemList[1].skillId == "LeapSlamPlayer" and env.weaponSet == 1 and mainGroup.set1
    and mainSkill.activeEffect.grantedEffect.id == "LeapSlamPlayer", "The selected Leap Slam is unavailable on weapon set I")
local flags = mainSkill.activeEffect.statSet.skillFlags
assert(flags.selfCast and not flags.disable and not flags.triggered and not flags.totem and not flags.trap and not flags.mine,
    "The selected Leap Slam must be a usable, self-used initial hit")
local invalid = supports.constraint(build)
assert(not invalid, invalid and invalid:gsub("The benchmark requires", "Import requires"))

local items = build.itemsTab
local mainHand = env.player.itemList["Weapon 1"]
local offHand = env.player.itemList["Weapon 2"]
local weapon
if mainHand and mainHand.type == "One Hand Mace" and offHand and offHand.type == "Shield" then weapon = "shield" end
if mainHand and mainHand.type == "Two Hand Mace" and not offHand and items.slots["Weapon 2"].selItemId == 0 then weapon = "two-handed" end
assert(weapon, "Equip a one-handed mace and shield or a two-handed mace with an empty off-hand in weapon set I")
for _, slot in ipairs(items.orderedSlots) do
    local item = items.items[slot.selItemId]
    if item and (not slot.weaponSet or slot.weaponSet == 1) then
        assert(items:IsItemValidForSlot(item, slot.slotName), "Invalid equipped item in " .. slot.slotName)
    end
end
local allocated, ascendancy = {}, {}
for id, node in pairs(build.spec.allocNodes) do
    assert(node.connectedToStart or node.isFreeAllocate or #node.intuitiveLeapLikesAffecting > 0,
        "Disconnected allocated passive " .. id)
    allocated[#allocated+1] = id
    if node.ascendancyName and node.type ~= "AscendClassStart" then ascendancy[#ascendancy+1] = id end
end
table.sort(allocated)
table.sort(ascendancy)
local metrics = supports.resources(out)
local stats = {dps="TotalDPS", averageDamage="AverageDamage", averageHit="AverageDamage", radiusMetres="AreaOfEffectRadiusMetres",
    attacksPerSecond="Speed", life="Life", armour="Armour", energyShield="EnergyShield", evasion="Evasion", lifeRegen="LifeRegenRecovery",
    physicalMaxHit="PhysicalMaximumHitTaken", blockChance="BlockChance", fireResistance="FireResist",
    coldResistance="ColdResist", lightningResistance="LightningResist", chaosResistance="ChaosResist"}
for key, stat in pairs(stats) do metrics[key] = assert(out[stat], "Missing PoB result: " .. stat) end
for key, value in pairs(metrics) do
    assert(type(value) == "number" and value == value and math.abs(value) < math.huge, "Nonfinite PoB result: " .. key)
end
local boss = build.configTab.input.enemyIsBoss or build.configTab:GetDefaultState("enemyIsBoss", "string")
local encounter = {enemyLevel = env.enemyLevel, enemyIsBoss = boss, configSetId = build.configTab.activeConfigSetId}
local scenario = string.format("Imported encounter: level %d, boss setting %s. DPS covers repeated initial Leap Slam hits.", env.enemyLevel, boss)
io.write(json.encode({
    choices = {level = level, weapon = weapon, priority = "balanced"},
    summary = {className = "Warrior", ascendancy = "Titan", treeVersion = "0_5", mainSkill = "Leap Slam",
        metrics = metrics, encounter = encounter, comparison = {scenario = scenario},
        selection = {treeSpec = specId, itemSet = itemSetId, skillSet = skillSetId, mainSocketGroup = build.mainSocketGroup,
            weaponSet = env.weaponSet, mainHand = mainHand.name, offHand = offHand and offHand.name},
        passives = {treeVersion = "0_5", allocatedNodeIds = allocated, ascendancyNodeIds = ascendancy,
            points = {used = used, ascendancyUsed = ascendUsed}},
    },
}))
