local M = {}

local core = { "Brutal", "Sturdy Metal", "Relentless", "Behemoth", "Beef", "Nimble Strength" }
local weaponRoutes = {
    shield = { "Defender's Resolve", "Lay Siege" },
    ["two-handed"] = { "Singular Purpose", "Colossal Weapon" },
}
local priorityRoutes = {
    balanced = {
        "Battle Fever", "Hard to Kill", "Resilient Soul", "Impact Force", "Prism Guard",
        "Split the Earth", "Unbending", "Smash", "Blade Catcher", "Polished Iron",
        "Cruel Methods", "Radial Force", "Unyielding", "Blood Rush", "Bestial Rage",
    },
    defense = {
        "Unbending", "Prism Guard", "Resilient Soul", "Hard to Kill", "Polished Iron",
        "Blade Catcher", "Heavy Armour", "Made to Last", "Titanic", "Tempered Defences",
        "Battle-hardened", "Heavy Drinker", "Impact Force", "Battle Fever", "Radial Force",
    },
    damage = {
        "Battle Fever", "Impact Force", "Split the Earth", "Skullcrusher", "Smash",
        "Blood Rush", "Bestial Rage", "Cruel Methods", "Radial Force", "Crushing Verdict",
        "Unbending", "Unyielding",
    },
}
local titanRoutes = {
    balanced = { "Mysterious Lineage", "Earthbreaker", "Crushing Impacts" },
    defense = { "Mysterious Lineage", "Stone Skin", "Earthbreaker" },
    damage = { "Earthbreaker", "Ancestral Empowerment", "Mysterious Lineage" },
}

local reasons = {
    ["Behemoth"] = "Adds maximum life and gives Leap Slam a chance to create an extra aftershock.",
    ["Nimble Strength"] = "Turns the Strength invested for maces into accuracy for Leap Slam.",
    ["Sturdy Metal"] = "Scales the armour on the starter's body armour.",
    ["Relentless"] = "Adds Strength, armour and life regeneration near the Warrior start.",
    ["Defender's Resolve"] = "Improves shield block and clears incoming heavy stun buildup faster.",
    ["Lay Siege"] = "Makes the shield's block chance contribute to attack damage.",
    ["Singular Purpose"] = "Trades some attack speed for stronger two-handed hits and stun buildup.",
    ["Vigilance"] = "Improves the shield's block chance and restores life on block.",
    ["Prism Guard"] = "Applies part of the character's armour to incoming elemental hit damage.",
    ["Resilient Soul"] = "Improves regeneration and recoups part of the damage taken as life.",
    ["Heavy Armour"] = "Adds armour based on the Strength requirements of the equipped helmet, gloves and boots.",
    ["Split the Earth"] = "Gives mace slams an additional chance to aftershock.",
    ["Battle Fever"] = "Adds physical damage and skill speed to the main attack.",
    ["Impact Force"] = "Scales Leap Slam's area hit and stun buildup.",
    ["Mysterious Lineage"] = "Multiplies maximum life against all damage types.",
    ["Stone Skin"] = "Multiplies the armour gained from the equipped body armour.",
    ["Earthbreaker"] = "Gives self-used slams a chance to create an extra aftershock.",
    ["Crushing Impacts"] = "Grants Crushing Blows and a damage multiplier against heavy-stunned enemies.",
    ["Ancestral Empowerment"] = "Ancestrally boosts every second self-used slam for stronger hits.",
}

-- Search backwards to the nearest node already in the plan. Sorting the neighbours
-- breaks ties independently of the hash order used when PoB constructs the tree.
local function pathToPlan(target, selected)
    local towardTarget = { [target.id] = target }
    local queue = { target }
    local index = 1
    while queue[index] do
        local node = queue[index]
        index = index + 1
        if selected[node.id] then
            local path = {}
            while node ~= target do
                node = towardTarget[node.id]
                path[#path + 1] = node
            end
            return path
        end
        local neighbours = {}
        for _, other in ipairs(node.linked) do
            local ordinary = other.type == "Normal" or other.type == "Notable"
            if not towardTarget[other.id] and other.ascendancyName == target.ascendancyName
                and (selected[other.id] or ordinary) and not other.unlockConstraint
                and not other.isFreeAllocate and not other.isMultipleChoiceOption and not other.containJewelSocket then
                towardTarget[other.id] = node
                neighbours[#neighbours + 1] = other
            end
        end
        table.sort(neighbours, function(a, b) return a.id < b.id end)
        for _, other in ipairs(neighbours) do queue[#queue + 1] = other end
    end
    error("No connected passive route to " .. target.dn)
end

local function addRoute(spec, names, lookup, selected, ordered, budget)
    for _, name in ipairs(names) do
        if #ordered == budget then return end
        local treeNode = assert(lookup[name:lower()], "Missing passive in pinned tree: " .. name)
        local target = assert(spec.nodes[treeNode.id], "Missing passive in active spec: " .. name)
        for _, node in ipairs(pathToPlan(target, selected)) do
            if #ordered == budget then return end
            selected[node.id] = true
            ordered[#ordered + 1] = node.id
        end
    end
end

function M.apply(build, options)
    local spec = build.spec
    local level, priority, weapon = options.level, options.priority, options.weapon
    assert(type(level) == "number" and level == math.floor(level) and level >= 65 and level <= 85, "Expected level 65–85")
    assert(priorityRoutes[priority] and weaponRoutes[weapon], "Unknown passive priority or weapon")
    assert(spec.curClassName == "Warrior", "The Leap Slam passive plan requires Warrior")

    local tree = spec.tree
    local titan = assert(tree.ascendNameMap.Titan, "Titan is missing from the active tree")
    local classStart = spec.curClass.startNodeId
    local ascendancyStart = titan.ascendClass.startNodeId
    local selected = { [classStart] = true, [ascendancyStart] = true }
    local ordered = {}
    local questPoints = build.acts[build.maxActs].questPoints
    local budget = level - 1 + questPoints
    local trials = level >= 75 and 3 or 2
    local ascendancyBudget = trials * 2

    addRoute(spec, core, tree.notableMap, selected, ordered, budget)
    addRoute(spec, weaponRoutes[weapon], tree.notableMap, selected, ordered, budget)
    if weapon == "shield" and priority == "defense" then
        addRoute(spec, { "Vigilance" }, tree.notableMap, selected, ordered, budget)
    end
    addRoute(spec, priorityRoutes[priority], tree.notableMap, selected, ordered, budget)
    assert(#ordered == budget, "Passive route ended before the level budget was spent")
    addRoute(spec, titanRoutes[priority], tree.ascendancyMap, selected, ordered, budget + ascendancyBudget)

    -- Use the same attribute overrides and node importer as PoB's native XML loader.
    -- Replacing the overrides also clears travel choices from the preceding revision.
    spec.hashOverrides = {}
    local strengthNodes = {}
    for _, id in ipairs(ordered) do
        if spec.nodes[id].isAttribute then
            spec:SwitchAttributeNode(id, 1)
            strengthNodes[#strengthNodes + 1] = id
        end
    end
    spec:ImportFromNodeList("Titan", nil, nil, 0, ordered, {}, spec.hashOverrides, {})
    local used, ascendancyUsed, secondary, _, set1, set2 = spec:CountAllocNodes()
    assert(used == budget and ascendancyUsed == ascendancyBudget, "PoB rejected one or more planned passive points")
    assert(secondary == 0 and set1 == 0 and set2 == 0, "Expected one ascendancy and a shared passive tree")
    assert(spec.allocNodes[classStart] and spec.allocNodes[ascendancyStart], "Missing Warrior or Titan starting node")

    local notables = {}
    local allocated = { classStart, ascendancyStart }
    local ascendancyNodes = {}
    for _, id in ipairs(ordered) do
        local node = assert(spec.allocNodes[id], "Missing allocated node " .. id)
        assert(node.connectedToStart, "Disconnected passive " .. id)
        assert(not node.isAttribute or node.dn == "Strength", "Missing Strength choice on " .. id)
        allocated[#allocated + 1] = id
        if node.ascendancyName then ascendancyNodes[#ascendancyNodes + 1] = id end
        if node.type == "Notable" then
            notables[#notables + 1] = { id = id, name = node.dn, reason = reasons[node.dn] or table.concat(node.sd, ". ") }
        end
    end
    table.sort(allocated)
    table.sort(strengthNodes)
    build.controls.characterLevel:SetText(level, true)
    return {
        treeVersion = spec.treeVersion, class = spec.curClassName, ascendancy = spec.curAscendClassName,
        priority = priority, weapon = weapon, allocatedNodeIds = allocated, ascendancyNodeIds = ascendancyNodes, notables = notables,
        attributeAllocations = { strength = strengthNodes },
        points = {
            level = level - 1, quest = questPoints, budget = budget, used = used,
            ascendancyBudget = ascendancyBudget, ascendancyUsed = ascendancyUsed,
        },
        assumptions = {
            string.format("All %d campaign quest points are earned and spent on the shared tree.", questPoints),
            string.format("%d Ascendancy trials completed for %d Titan points.", trials, ascendancyBudget),
            "Attribute travel nodes grant Strength for mace requirements, accuracy through Nimble Strength, and life.",
        },
    }
end

return M
