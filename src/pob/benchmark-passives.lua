-- Fund a short connected route with expendable leaves of the same tree.
-- Refund only simple hit/area modifiers. Utility, jewels, ascendancy,
-- attribute choices and any unmodelled aftershock chances are retained.
local M = {}
local refundable = {
    ["Melee Damage"] = true, ["Melee Damage with Hits at Close Range"] = true,
    ["Attack Damage"] = true, ["Physical Damage"] = true, ["Attack Area Damage"] = true,
    ["Area Damage"] = true, ["Area of Effect for Attacks"] = true, ["Area of Effect"] = true,
    ["Critical Hit Chance for Attacks"] = true, ["Critical Damage Bonus for Attack Damage"] = true,
}

function M.isHitOrAreaModifier(line)
    return refundable[line:match("^%d+%% increased (.+)$")] == true
end

local function shared(node)
    return (node.type == "Normal" or node.type == "Notable") and not node.ascendancyName and not node.isAttribute
        and not node.isGrantedPassive and not node.isMultipleChoiceOption and (node.allocMode or 0) == 0
end

local function canRefund(node)
    if not node.alloc or not shared(node) or #node.depends ~= 1 or node.depends[1] ~= node then return false end
    if #node.sd == 0 then return false end
    for _, line in ipairs(node.sd) do
        if not M.isHitOrAreaModifier(line) then return false end
    end
    return true
end

local function canAdd(node)
    if node.alloc or not shared(node) or not node.path or #node.path > 4 then return false end
    for _, part in ipairs(node.path) do
        if not shared(part) then return false end
    end
    return #node.path > 0
end

function M.challenge(build, recalculate, eligible)
    local spec = build.spec
    local changes = {}
    for step = 1, 3 do
        local calc, base = build.calcsTab:GetMiscCalculator()
        local leaves = {}
        for _, node in pairs(spec.allocNodes) do
            if canRefund(node) then
                local cost = base.TotalDPS - calc({removeNodes = {[node] = true}}, false).TotalDPS
                table.insert(leaves, {node = node, cost = cost})
            end
        end
        table.sort(leaves, function(a, b)
            if a.cost ~= b.cost then return a.cost < b.cost end
            return a.node.id < b.node.id
        end)
        local best
        for _, goal in pairs(spec.nodes) do
            if canAdd(goal) and #goal.path <= #leaves then
                local additions, roots = {}, {}
                for _, part in ipairs(goal.path) do
                    additions[part] = true
                    for _, n in ipairs(part.linked) do
                        if n.alloc and (n.allocMode or 0) == 0 then roots[n] = true end
                    end
                end
                -- Try separate refund sets so removing area or hit damage can be
                -- evaluated independently. Every candidate pays the whole path cost.
                for start = 1, #leaves do
                    local removals, refund = {}, {}
                    for i = start, #leaves do
                        local leaf = leaves[i].node
                        if not roots[leaf] then
                            removals[leaf] = true
                            table.insert(refund, leaf)
                            if #refund == #goal.path then break end
                        end
                    end
                    if #refund == #goal.path then
                        local out = calc({removeNodes = removals, addNodes = additions}, false)
                        if out.TotalDPS > base.TotalDPS + 0.001 and eligible(out)
                            and (not best or out.TotalDPS > best.dps + 0.001 or
                                (math.abs(out.TotalDPS - best.dps) <= 0.001 and goal.id < best.goal.id)) then
                            best = {goal = goal, path = goal.path, refund = refund, dps = out.TotalDPS}
                        end
                    end
                end
            end
        end
        if not best then break end
        local state, points = spec:CreateUndoState(), {spec:CountAllocNodes()}
        local previous = build.calcsTab.mainEnv.player.output.TotalDPS
        local removed, added = {}, {}
        for _, n in ipairs(best.refund) do
            spec:DeallocNode(n)
            table.insert(removed, {id = n.id, name = n.dn})
        end
        spec:AllocNode(best.goal, best.path)
        recalculate()
        local out = build.calcsTab.mainEnv.player.output
        local legal = true
        for i, count in ipairs({spec:CountAllocNodes()}) do legal = legal and count == points[i] end
        for _, n in ipairs(best.path) do
            legal = legal and n.alloc and n.connectedToStart
            table.insert(added, {id = n.id, name = n.dn})
        end
        if not legal or not eligible(out) or out.TotalDPS <= previous + 0.001 then
            spec:RestoreUndoState(state)
            recalculate()
            break
        end
        table.insert(changes, {removed = removed, added = added})
    end
    return changes
end
return M
