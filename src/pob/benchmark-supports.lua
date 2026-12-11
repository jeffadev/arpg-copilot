-- Call challenge(build, recalculate[, eligible]) AFTER importing and calculating
-- the normalized baseline. recalculate() refreshes mainEnv on the same build.
-- eligible(build, gemListIndex, oldName, newName) may return false, reason.
-- On return the build contains the best eligible swap, or its original links.
local challenger = {}

-- Ordinary cuttable supports with direct hit, attack speed, accuracy, crit,
-- conversion/gain or penetration effects that PoB can score on the initial hit.
-- No configuration switches, triggered damage or extra aftershocks are added.
local catalog = {
    "AddedColdDamageSupport", "AddedFireDamageSupport", "AddedLightningDamageSupport",
    "AddedChaosDamageSupport", "BrutalitySupport", "BrutalitySupportTwo", "BrutalitySupportThree",
    "CloseCombatSupport", "CloseCombatSupportTwo", "ConcentratedAreaSupport",
    "ColdPenetrationSupport", "FirePenetrationSupport", "FirePenetrationSupportTwo", "LightningPenetrationSupport",
    "ElementalArmamentSupport", "ElementalArmamentSupportTwo", "ElementalArmamentSupportThree",
    "ElementalFocusSupport", "FistOfWarSupport", "FistOfWarSupportTwo", "FistOfWarSupportThree",
    "HeftSupport", "IncreasedCriticalDamageSupport", "MeleePhysicalDamageSupport",
    "PinpointCritical", "RapidAttacksSupport", "RapidAttacksSupportTwo", "RapidAttacksSupportThree",
    "HeightenedAccuracySupport", "HeightenedAccuracySupportTwo",
}

-- Release 0.6.0 contains the game's 0.2-era support catalog. Similar names
-- across eras can have different effects, levels and uncut tiers.
local historicCatalog = {
    "AddedColdDamageSupport", "AddedFireDamageSupport", "AddedLightningDamageSupport",
    "AddedChaosDamageSupport", "AdditionalAccuracySupport", "BrutalitySupport", "CloseCombatSupport",
    "ConcentratedEffectSupport", "ColdPenetrationSupport", "FirePenetrationSupport", "LightningPenetrationSupport",
    "ElementalFocusSupport", "FasterAttackSupport", "FistOfWarSupport", "HeftSupport", "IncreasedCriticalDamageSupport",
    "MeleePhysicalDamageSupport", "PinpointCritical", "WeaponElementalDamageSupport",
}

local function supportNames(group)
    local names = {}
    for index = 2, #group.gemList do
        names[#names + 1] = group.gemList[index].nameSpec
    end
    return names
end

local function ordinary(gem)
    return gem and gem.grantedEffect.support and gem.Tier and gem.Tier > 0
        and gem.naturalMaxLevel == 1 and not gem.grantedEffect.isLineage
        and not gem.tags.lineage and not gem.tags.persistent and not gem.tags.grants_active_skill
        and not gem.grantedEffect.hidden and not gem.grantedEffect.fromItem
        and #gem.grantedEffectList == 1
end

local function mainConstraint(build, group)
    local env = build.calcsTab.mainEnv
    local skill = env.player.mainSkill
    if not group or not group.enabled or group.source or group.noSupports or not skill
        or skill.socketGroup ~= group or skill.activeEffect.grantedEffect.id ~= "LeapSlamPlayer"
        or skill.activeEffect.srcInstance ~= group.gemList[1] then
        return "Select an enabled, socketed Leap Slam in the active skill set."
    end
    if (env.weaponSet and not group["set" .. env.weaponSet]) or group.slotEnabled == false
        or skill.activeEffect.statSet.index ~= 1 or skill.activeEffect.statSet.skillFlags.disable
        or skill.skillData.triggered or skill.skillTypes[SkillType.UsedByProxy] or (group.groupCount or 1) ~= 1 then
        return "The benchmark requires self-used initial-hit Leap Slam in its assigned weapon set."
    end
    if next(env.crossLinkedSupportGroups or {}) then
        return "Cross-linked socket groups require a separate support audit."
    end
    if #group.gemList > 6 then return "Leap Slam has more than five occupied support sockets." end
    for index = 2, #group.gemList do
        local gem = group.gemList[index]
        if gem.errMsg or not gem.gemData or not gem.gemData.grantedEffect.support then
            return "Leap Slam contains an unknown gem or another active skill."
        end
    end
end

-- PoB may silently drop an incompatible support, supersede a member of a
-- support family, or calculate a disabled main skill. Check actual gem instance
-- identity: matching only an effect name would miss a duplicate in another socket.
local function linkConstraint(build, mainGroup, sourceNotes)
    local env = build.calcsTab.mainEnv
    local applied = {}
    for _, skill in ipairs(env.player.activeSkillList) do
        local group = skill.socketGroup
        local flags = skill.activeEffect.statSet and skill.activeEffect.statSet.skillFlags
        if group and group.enabled and flags and not flags.disable then
            for _, effect in ipairs(skill.effectList) do
                if effect.srcInstance then applied[effect.srcInstance] = true end
            end
        end
    end
    local historic = not build.skillsTab.GetSocketGroupWeaponSet
    local colours = {0, 0, 0}
    for _, group in ipairs(build.skillsTab.socketGroupList) do
        -- PoB can defer the other set's bare, item-granted default attack.
        local deferred = group.source == "Default Attack" and #group.gemList == 1 and group.usingSkillSet ~= env.weaponSet
        -- These calculated groups regenerate synthetic instances between PoB
        -- passes. They contain no socketed gems or editable supports.
        local generated = group.source == "Thorns" or group.source == "Explode"
        if group.enabled and not deferred and not generated then
            local supportCount = 0
            for _, gem in ipairs(group.gemList) do
                if gem.enabled then
                    local effect = gem.grantedEffect or (gem.gemData and gem.gemData.grantedEffect)
                    if gem.errMsg or not effect or not applied[gem] then
                        local name = gem.nameSpec ~= "" and gem.nameSpec or gem.skillId or "Unknown gem"
                        return name .. " is enabled but inactive in " .. (group.displayLabel or "a socket group") .. "."
                    end
                    if effect.support then
                        supportCount = supportCount + 1
                        if historic and gem.gemData and colours[effect.color] then
                            colours[effect.color] = colours[effect.color] + 1
                        end
                        if sourceNotes and gem.gemData and gem.level > gem.gemData.naturalMaxLevel then
                            sourceNotes[#sourceNotes + 1] = string.format("%s in %s is saved at level %d (natural maximum %d). Its imported level is retained.",
                                gem.nameSpec, group.displayLabel, gem.level, gem.gemData.naturalMaxLevel)
                        end
                    end
                    if (gem.reqLevel or 0) > build.characterLevel then
                        return gem.nameSpec .. " requires character level " .. gem.reqLevel .. "."
                    end
                    if not group.source and gem.gemData and not effect.support and (gem.level < (gem.gemData.Tier or 0) or gem.level > gem.gemData.naturalMaxLevel) then
                        return gem.nameSpec .. " has an out-of-range cut gem level."
                    end
                end
            end
            if supportCount > 5 then return "An enabled group exceeds five support sockets." end
        end
    end
    -- Release 0.6.0 tabulates support colours but omits their cumulative
    -- attribute requirement from ReqStr/ReqDex/ReqInt. Count real support
    -- gems only: e.g. Armour Breaker inside Ancestral Warrior Totem is a skill.
    if historic then
        for colour, attr in ipairs({"Str", "Dex", "Int"}) do
            if colours[colour] * 5 > env.player.output[attr] then
                return "The equipped support gems require " .. colours[colour] * 5 .. " " .. attr .. "."
            end
        end
    end

    -- A support that also grants a secondary skill must still apply to Leap Slam itself.
    local onLeap = {}
    for _, effect in ipairs(env.player.mainSkill.effectList) do
        if effect.srcInstance then onLeap[effect.srcInstance] = true end
    end
    for _, gem in ipairs(mainGroup.gemList) do
        if gem.enabled and not onLeap[gem] then return gem.nameSpec .. " does not apply to Leap Slam." end
    end
end

local function costConstraint(out)
    for _, pool in ipairs({"Mana", "Spirit", "Life"}) do
        if out[pool .. "Unreserved"] < 0 then return pool .. " reservation exceeds the available pool." end
    end
    -- Leap Slam normally costs mana. Decline special costs that need a separate
    -- resource model, including simultaneous ES and mana payments or rage use.
    for _, stat in ipairs({"ESCost", "WardCost", "RageCost", "SoulCost", "ManaPercentCost",
        "LifePercentCost", "ESPercentCost", "WardPercentCost", "UnreservedManaPercentCost"}) do
        if (out[stat] or 0) > 0 then return "Leap Slam has a special resource cost: " .. stat .. "." end
    end
    if not out.ManaCost or out.ManaCost > (out.ManaCostPayablePool or out.ManaUnreserved) then
        return "The character cannot pay the mana cost of one Leap Slam."
    end
    if (out.LifeCost or 0) >= out.LifeUnreserved then
        return "The character cannot pay the life cost of one Leap Slam and survive."
    end
    for _, cost in ipairs({"LifeCost", "ManaCost", "ESCost", "RageCost", "WardCost", "ManaPercentCostPercentCost", "LifePercentCostPercentCost"}) do
        local warnings = out[cost .. "WarningList"]
        if warnings and #warnings > 0 then return "PoB reports an unaffordable " .. cost .. " on " .. warnings[1] .. "." end
    end
end

local function constraint(build, group, sourceNotes)
    local env = build.calcsTab.mainEnv
    local out = env.player.output
    local reason = mainConstraint(build, group) or linkConstraint(build, group, sourceNotes)
    if reason then return reason end
    if env.weaponSetEnvs and next(env.weaponSetEnvs) then
        return "Enabled skills span weapon sets with separate attribute or resource budgets."
    end
    local warnings = {}
    for warning, entries in pairs(env.itemWarnings) do
        if next(entries) then warnings[#warnings + 1] = warning end
    end
    if #warnings > 0 then
        table.sort(warnings)
        return "PoB loadout warning: " .. table.concat(warnings, ", ") .. "."
    end
    for _, attr in ipairs({"Str", "Dex", "Int"}) do
        if not out[attr] or out[attr] < (out["Req" .. attr] or 0) then
            return "The build does not meet its " .. attr .. " requirements."
        end
    end
    local items = {}
    if env.itemSlotIndex then
        for item in pairs(env.itemSlotIndex) do items[item] = true end
    else
        for _, item in pairs(env.player.itemList) do items[item] = true end
        for item in pairs(env.flasks) do items[item] = true end
        for item in pairs(env.charms) do items[item] = true end
    end
    for item in pairs(items) do
        if item.requirements and (item.requirements.level or 0) > build.characterLevel then
            return item.name .. " requires character level " .. item.requirements.level .. "."
        end
    end
    if not (out.TotalDPS and out.TotalDPS > 0 and out.TotalDPS < math.huge and out.AverageDamage > 0) then
        return "PoB did not calculate positive finite initial-hit DPS."
    end
    return costConstraint(out)
end

function challenger.resources(out)
    local result = {spiritUnreserved = out.SpiritUnreserved}
    for _, pool in ipairs({"Mana", "Life"}) do
        local key = pool:lower()
        local spending = (out[pool .. "Cost"] or 0) * out.Speed
        -- Both releases expose a finalized rate including instant leech.
        -- v0.6.0 applies its leech cap and recovery modifier to the timed part.
        local leech = out[pool .. "LeechRateTotal"] or out[pool .. "LeechRate"] or 0
        local recovery = (out[pool .. "RegenRecovery"] or 0) + leech + (out[pool .. "OnHitRate"] or 0)
        result[key .. "Cost"] = out[pool .. "Cost"] or 0
        result[key .. "Unreserved"] = out[pool .. "Unreserved"]
        result[key .. "SpentPerSecond"] = spending
        result[key .. "LeechPerSecond"] = leech
        result[key .. "RecoveredPerSecond"] = recovery
        result[key .. "ShortfallPerSecond"] = math.max(0, spending - recovery)
    end
    return result
end

function challenger.constraint(build)
    return constraint(build, build.skillsTab.socketGroupList[build.mainSocketGroup])
end

local function newSupport(data, old)
    return { gemId = data.id, level = 1, quality = 0, count = 1, enabled = true,
        enableGlobal1 = old.enableGlobal1, enableGlobal2 = old.enableGlobal2,
        corrupted = false, corruptLevel = 0, statSet = {}, statSetCalcs = {} }
end

-- replaceable(gem, inCatalog) can protect an existing socket before testing it.
function challenger.challenge(build, recalculate, eligible, replaceable)
    local skills = build.skillsTab
    local group = skills.socketGroupList[build.mainSocketGroup]
    local result = { status = "unsupported", evaluated = 0, eligible = 0, rejected = {}, catalog = {}, changes = {}, sourceNotes = {} }
    local reason = constraint(build, group, result.sourceNotes)
    if reason then
        result.reason = reason
        return result
    end

    local out = build.calcsTab.mainEnv.player.output
    result.baselineDps, result.candidateDps = out.TotalDPS, out.TotalDPS
    result.baselineSupports, result.candidateSupports = supportNames(group), supportNames(group)
    result.baselineResources, result.candidateResources = challenger.resources(out), challenger.resources(out)
    local candidates, inCatalog = {}, {}
    for _, suffix in ipairs(skills.GetSocketGroupWeaponSet and catalog or historicCatalog) do
        local gem = assert(build.data.gems["Metadata/Items/Gems/SkillGem" .. suffix], "Missing pinned support: " .. suffix)
        assert(ordinary(gem), "Expected a standard cuttable support: " .. gem.name)
        candidates[#candidates + 1] = gem
        inCatalog[gem.id] = true
        result.catalog[#result.catalog + 1] = gem.name
    end
    local function refresh()
        skills:ProcessSocketGroup(group)
        skills:UpdateGlobalGemCountAssignments()
        recalculate()
    end
    local function evaluate(index, old, gem)
        group.gemList[index] = newSupport(gem, old)
        refresh()
        local rejection = constraint(build, group)
        if rejection then return rejection end
        result.evaluated = result.evaluated + 1
        if eligible then
            local ok, why = eligible(build, index, old.nameSpec, gem.name)
            if not ok then return why or "Runner eligibility rule" end
        end
        result.eligible = result.eligible + 1
    end

    -- Only a single occupied, enabled socket can change. Keep each original
    -- instance for exact restoration, including its quality, flags and notes.
    local best, tested = nil, false
    for index = 2, #group.gemList do
        local old = group.gemList[index]
        if old.enabled and ordinary(old.gemData) and old.level == 1 and (old.count or 1) == 1
            and (not replaceable or replaceable(old, inCatalog[old.gemId] == true)) then
            for _, gem in ipairs(candidates) do
                if gem.id ~= old.gemId and gem.Tier <= old.gemData.Tier then
                    tested = true
                    local ok, rejection = pcall(evaluate, index, old, gem)
                    if not ok then
                        group.gemList[index] = old
                        refresh()
                        error(rejection, 0)
                    end
                    if rejection then
                        result.rejected[rejection] = (result.rejected[rejection] or 0) + 1
                    else
                        local candidate = build.calcsTab.mainEnv.player.output
                        -- Socket position and then catalog order give reproducible ties.
                        if candidate.TotalDPS > result.candidateDps * (1 + 1e-9) then
                            result.candidateDps = candidate.TotalDPS
                            best = { index = index, gem = gem }
                        end
                    end
                end
            end
            group.gemList[index] = old
        end
    end
    if best then
        local old = group.gemList[best.index]
        result.changes[1] = { socket = best.index, from = old.nameSpec, to = best.gem.name,
            fromTier = old.gemData.Tier, toTier = best.gem.Tier }
        group.gemList[best.index] = newSupport(best.gem, old)
    end
    if tested then refresh() end
    out = build.calcsTab.mainEnv.player.output
    assert(not constraint(build, group) and math.abs(out.TotalDPS - result.candidateDps) <= 1e-7 * result.candidateDps,
        "The selected support comparison did not reproduce.")
    result.candidateDps, result.candidateSupports, result.candidateResources = out.TotalDPS, supportNames(group), challenger.resources(out)
    if best then
        result.status = "improved"
    else
        result.status = "unchanged"
        result.reason = tested and "No eligible one-support substitution improved initial-hit DPS." or "No enabled ordinary support has a known replacement tier."
    end
    return result
end

return challenger
