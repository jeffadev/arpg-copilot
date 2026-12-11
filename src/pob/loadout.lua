-- Designed for fresh headless PoB builds. All item rolls and gem IDs come from
-- the engine's own data so the editable items and socket groups survive export.
local loadout = {}

local variants = { impact = "MeleePhysicalDamageSupport", tempo = "RapidAttacksSupportTwo" }
local priorities = { balanced = true, defense = true, damage = true }
local gemPrefix = "Metadata/Items/Gems/SkillGem"
local function checkOptions(o)
    assert(type(o.level) == "number" and o.level == math.floor(o.level) and o.level >= 65 and o.level <= 85, "Expected a level from 65 through 85")
    assert(o.weapon == "shield" or o.weapon == "two-handed", "Expected shield or two-handed weapon")
    assert(priorities[o.priority], "Expected balanced, defense, or damage priority")
end

-- The first three fields specify slot, rare title and base. Remaining fields
-- are actual crafting affix IDs. Flasks and the charm use normal bases.
local function equipmentPlan(o)
    local shield = o.weapon == "shield"
    local gear = {
        { "Weapon 1", "Stone Knuckle", shield and "Bandit Mace" or "Heavy Greathammer", "LocalIncreasedPhysicalDamagePercent5",
            shield and "LocalAddedPhysicalDamage5" or "LocalAddedPhysicalDamageTwoHand5", "LocalIncreasedAttackSpeed4", "ManaLeechLocal2" },
        { "Helmet", "Iron Brow", "Goliath Greathelm", "IncreasedLife7", "Strength5", "LightningResist5", "ColdResist5" },
        { "Body Armour", "Rampart Shell", "Champion Cuirass", "IncreasedLife8", "LocalIncreasedPhysicalDamageReductionRatingPercent5", "FireResist5", "ColdResist5" },
        { "Gloves", "Forge Grip", "Titan Mitts", "IncreasedLife6", "IncreasedAccuracy6", "IncreasedAttackSpeed3", "FireResist5", "Strength5" },
        { "Boots", "Ground Ward", "Carved Greaves", "MovementVelocity4", "IncreasedLife6", "LightningResist5", "FireResist5" },
        { "Amulet", "Stone Pendant", "Amber Amulet", "IncreasedLife6", "Strength5", "AllResistances4", "ChaosResist3" },
        { "Ring 1", "Cinder Band", "Ruby Ring", "IncreasedLife5", "Strength5", "ColdResist5", "LightningResist5" },
        { "Ring 2", "Storm Band", "Topaz Ring", "IncreasedLife6", "FireResist5", "ChaosResist3", "AllResistances3" },
        { "Belt", "Stone Girdle", "Plate Belt", "IncreasedLife8", "Strength5", "ColdResist5" },
        { "Charm 1", false, "Thawing Charm" },
        { "Flask 1", false, "Ultimate Life Flask" },
        { "Flask 2", false, "Ultimate Mana Flask" },
    }
    if shield then
        table.insert(gear, 2, { "Weapon 2", "Granite Guard", "Noble Tower Shield", "LocalBlockChance2", "IncreasedLife7", "ChaosResist3" })
    end
    return gear
end

local function makeItem(data, row)
    local title, baseName = row[2], row[3]
    local base = assert(data.getItemBase(baseName), "Missing base " .. baseName)
    local raw = { title and "Rarity: RARE" or "Rarity: NORMAL" }
    if title then table.insert(raw, title) end
    table.insert(raw, baseName)
    table.insert(raw, "Item Level: 65")
    if base.quality then table.insert(raw, "Quality: " .. (title and 10 or 0)) end
    if title then table.insert(raw, "Crafted: true") end
    table.insert(raw, "Implicits: " .. #base.implicitLines)
    for _, line in ipairs(base.implicitLines) do
        -- Use one charm slot, a base roll available throughout the campaign.
        table.insert(raw, itemLib.applyRange(line, line:find("Charm Slot", 1, true) and 0 or 0.5))
    end

    local item = new("Item"):Item(table.concat(raw, "\n"))
    if title then
        local counts, groups = { Prefix = 0, Suffix = 0 }, {}
        for i = 4, #row do
            local id = row[i]
            local mod = assert(item.affixes[id], "Unknown affix " .. id)
            assert(mod.level <= item.itemLevel and item:GetModSpawnWeight(mod) > 0, id .. " cannot roll on this item level 65 " .. baseName)
            assert(not groups[mod.group], "Conflicting affixes on " .. baseName)
            groups[mod.group] = true
            counts[mod.type] = counts[mod.type] + 1
            assert(counts[mod.type] <= 3, "Too many " .. mod.type .. " modifiers on " .. baseName)
            local affixes = mod.type == "Prefix" and item.prefixes or item.suffixes
            affixes[counts[mod.type]] = { modId = id, range = id == "ManaLeechLocal2" and 0 or 0.5 }
        end
        item:Craft()
    end
    return item
end

local function skillPlan(variant)
    return {
        { "LeapSlam", "BrutalitySupportTwo", variants[variant] },
        { "ArmourBreaker", "ArmourBreakSupportTwo", "StunSupport" },
        { "SeismicCry" },
        { "OverwhelmingPresence" },
    }
end

local function gemLevel(gem, characterLevel)
    if gem.grantedEffect.support then return 1 end
    -- A level 18 uncut is a sufficient ceiling for a starter.
    for level = math.min(18, gem.naturalMaxLevel), gem.Tier, -1 do
        if gem.grantedEffect.levels[level].levelRequirement <= characterLevel then return level end
    end
    error("Cannot equip " .. gem.name .. " at character level " .. characterLevel)
end

local function itemSummary(slot, item)
    local result = { slot = slot, base = item.baseName, name = item.title or item.baseName,
        rarity = item.rarity, itemLevel = item.itemLevel, quality = item.quality,
        requiredLevel = item.requirements.level, implicits = {}, affixes = {} }
    for _, mod in ipairs(item.implicitModLines) do table.insert(result.implicits, mod.line) end
    for _, mod in ipairs(item.explicitModLines) do table.insert(result.affixes, mod.line) end
    return result
end

function loadout.apply(build, options, supportVariant)
    checkOptions(options)
    assert(variants[supportVariant], "Expected impact or tempo support variant")
    local items, skills = build.itemsTab, build.skillsTab
    local summary = { equipment = {}, skills = {}, supportVariant = supportVariant,
        comparisonSupport = build.data.gems[gemPrefix .. variants[supportVariant]].name,
        assumptions = {
            "Item level 65 rares use ordinary affixes. Weapons and armour have 10% quality. No runes or uniques are required.",
            "All cut gems have zero quality and use at most the two starting support sockets. Overwhelming Presence needs 30 Spirit from campaign rewards.",
            "Life and mana flasks are available on use. The Thawing Charm triggers on freeze.",
        },
        rationale = {
            "Use Armour Breaker to fully break armour, then land Leap Slam to consume it for extra Heavy Stun buildup. Leap Slam cannot break armour itself.",
            "Use Seismic Cry on a primed enemy to inflict Heavy Stun, or hit an already Heavy Stunned target to empower a subsequent slam with an aftershock.",
            "Overwhelming Presence lowers nearby enemies' stun threshold. Mana leech on the physical mace and a mana flask support repeated attacks.",
        },
    }

    if options.weapon == "two-handed" then items.slots["Weapon 2"]:SetSelItemId(0) end
    for _, row in ipairs(equipmentPlan(options)) do
        local slot, item = items.slots[row[1]], makeItem(build.data, row)
        assert(items:IsItemValidForSlot(item, row[1]), item.baseName .. " is invalid for " .. row[1])
        if slot.selItemId ~= 0 then item.id = slot.selItemId end
        items:AddItem(item, true)
        slot:SetSelItemId(item.id)
        table.insert(summary.equipment, itemSummary(row[1], item))
    end
    items:PopulateSlots()

    for _, row in ipairs(skillPlan(supportVariant)) do
        local group = { enabled = true, label = "", gemList = {}, set1 = true, set2 = false,
            mainActiveSkill = 1, mainActiveSkillCalcs = 1, includeInFullDPS = row[1] == "LeapSlam" }
        local groupSummary = { supports = {} }
        for index, suffix in ipairs(row) do
            local id = gemPrefix .. suffix
            local gem = assert(build.data.gems[id], "Missing gem " .. id)
            local level = gemLevel(gem, options.level)
            table.insert(group.gemList, { gemId = id, level = level, quality = 0, enabled = true, count = 1,
                enableGlobal1 = true, enableGlobal2 = false, corrupted = false, corruptLevel = 0, statSet = {}, statSetCalcs = {} })
            if index == 1 then
                groupSummary.name, groupSummary.level = gem.name, level
            else
                table.insert(groupSummary.supports, gem.name)
            end
        end
        skills:ProcessSocketGroup(group)
        local groupIndex = #skills.socketGroupList + 1
        for index, existing in ipairs(skills.socketGroupList) do
            local gem = existing.gemList[1]
            if not existing.source and gem and gem.gemId == group.gemList[1].gemId then groupIndex = index break end
        end
        skills.socketGroupList[groupIndex] = group
        if row[1] == "LeapSlam" then
            build.mainSocketGroup = groupIndex
            build.calcsTab.input.skill_number = groupIndex
            skills:SetDisplayGroup(group)
        end
        table.insert(summary.skills, groupSummary)
    end
    skills:UpdateGlobalGemCountAssignments()
    build.buildFlag = true
    return summary
end

local function validateItems(build, options, env)
    local items = build.itemsTab
    local maxLevel = 0
    assert(not items.activeItemSet.useSecondWeaponSet, "Starter requires weapon set I")
    if options.weapon == "two-handed" then assert(items.slots["Weapon 2"].selItemId == 0, "Two-handed setup requires an empty off-hand") end
    for _, row in ipairs(equipmentPlan(options)) do
        local slot = row[1]
        local item = assert(items.items[items.slots[slot].selItemId], "Missing equipped item in " .. slot)
        assert(item.baseName == row[3] and items:IsItemValidForSlot(item, slot), "Unexpected or invalid item in " .. slot)
        assert(item.rarity == (row[2] and "RARE" or "NORMAL"), "Incorrect rarity in " .. slot)
        assert(item.requirements.level <= options.level, slot .. " requires level " .. item.requirements.level)
        maxLevel = math.max(maxLevel, item.requirements.level)
        if row[2] then
            assert(env.player.itemList[slot] == item, slot .. " is absent from the calculation")
            assert(#item.explicitModLines == #row - 3, "Missing rare modifiers in " .. slot)
            for _, mod in ipairs(item.explicitModLines) do
                assert(not mod.extra and not mod.disabled and #mod.modList > 0, slot .. " has an inactive modifier: " .. mod.line)
            end
        else
            assert(env.itemSlotIndex[item], slot .. " is absent from the calculation")
        end
    end
    local weapon = env.player.weaponData1
    assert(weapon.type == (options.weapon == "shield" and "One Hand Mace" or "Two Hand Mace"), "Wrong calculated main-hand weapon")
    return maxLevel
end

local function validateSkills(build, options, env)
    local main = assert(env.player.mainSkill, "Main skill was not calculated")
    assert(main.activeEffect.grantedEffect.id == "LeapSlamPlayer", "PoB did not select Leap Slam")
    local mainGems = main.socketGroup.gemList
    local comparison = mainGems[3] and mainGems[3].gemId
    local variant = comparison == gemPrefix .. variants.impact and "impact" or "tempo"
    local expected = skillPlan(variant)
    local seen, supportCount, skillCount, maxLevel = {}, 0, 0, 0
    for _, group in ipairs(build.skillsTab.socketGroupList) do
        if not group.source then
            skillCount = skillCount + 1
            local first = assert(group.gemList[1], "Empty skill group")
            local row
            for _, candidate in ipairs(expected) do
                if first.gemId == gemPrefix .. candidate[1] then row = candidate break end
            end
            assert(row, "Unexpected skill group " .. tostring(first.nameSpec))
            assert(not seen[first.gemId], "Duplicate skill group " .. first.nameSpec)
            seen[first.gemId] = true
            assert(group.enabled and group.set1 ~= false, first.nameSpec .. " is disabled for weapon set I")
            local active
            for _, skill in ipairs(env.player.activeSkillList) do
                if skill.socketGroup == group and skill.activeEffect.grantedEffect.id == first.skillId then active = skill break end
            end
            assert(active and not active.activeEffect.statSet.skillFlags.disable, first.nameSpec .. " is unusable: " .. tostring(active and active.disableReason))
            assert(#group.gemList == #row and #group.gemList <= 3, first.nameSpec .. " has missing or excess support sockets")
            for index, gem in ipairs(group.gemList) do
                assert(gem.enabled and not gem.errMsg and gem.gemData and gem.gemId == gemPrefix .. row[index], "Invalid gem in " .. first.nameSpec .. " socket " .. index)
                assert(gem.level <= gem.gemData.naturalMaxLevel and gem.level >= (index == 1 and gem.gemData.Tier or 1),
                    "Invalid cut gem level for " .. gem.nameSpec)
                local required = gem.gemData.grantedEffect.levels[gem.level].levelRequirement
                assert(required <= options.level, gem.nameSpec .. " requires level " .. required)
                maxLevel = math.max(maxLevel, required)
                if index > 1 then
                    local applies = false
                    for _, effect in ipairs(active.effectList) do
                        if effect.grantedEffect.id == gem.skillId then applies = true break end
                    end
                    assert(applies, gem.nameSpec .. " does not support " .. first.nameSpec)
                    supportCount = supportCount + 1
                end
            end
        end
    end
    assert(skillCount == #expected, "Missing starter utility skill")
    local slots = env.modDB:Sum("BASE", nil, "SkillSlots")
    assert(skillCount <= slots, "Skill slot limit exceeded")
    return { activeGroups = skillCount, availableSkillSlots = slots, supportedLinks = supportCount, maxGemLevelRequirement = maxLevel, supportVariant = variant }
end

function loadout.validate(build, options)
    checkOptions(options)
    assert(build.characterLevel == options.level, "Character level differs from requested level")
    local env = assert(build.calcsTab.mainEnv, "Calculate the build before validating it")
    local output = assert(build.calcsTab.mainOutput, "Missing PoB output")
    local maxItemLevel = validateItems(build, options, env)
    local result = validateSkills(build, options, env)
    result.attributes = {}
    for _, attr in ipairs({ "Str", "Dex", "Int" }) do
        -- The engine takes the maximum across equipped items, active gems and
        -- cumulative support requirements, including requirement modifiers.
        local have, required = output[attr], output["Req" .. attr] or 0
        local source = output["Req" .. attr .. "Item"] or {}
        local label = source.sourceSlot or (source.sourceGem and source.sourceGem.nameSpec) or source.source or "loadout"
        assert(have and have >= required, ("%s requires %d %s, character has %s"):format(label, required, attr, tostring(have)))
        result.attributes[attr] = { available = have, required = required }
    end
    -- PoB clamps SpiritReserved to the available pool even if the aura costs more.
    assert(output.Spirit >= 30 and output.SpiritUnreserved >= 0, "Insufficient Spirit for Overwhelming Presence")
    assert(output.SpiritReserved == 30, "Overwhelming Presence must reserve 30 Spirit")
    assert(output.ManaCost and output.ManaCost > 0 and output.ManaCost <= output.ManaUnreserved, "Leap Slam cannot pay its mana cost")
    assert(output.AverageDamage and output.AverageDamage > 0, "Leap Slam has no calculated hit damage")
    for warning, entries in pairs(env.itemWarnings) do
        assert(not next(entries), "PoB loadout warning: " .. warning)
    end
    result.spirit = { available = output.Spirit, reserved = output.SpiritReserved, remaining = output.SpiritUnreserved }
    result.manaCost = output.ManaCost
    result.maxItemLevelRequirement = maxItemLevel
    result.ok = true
    return result
end

return loadout
