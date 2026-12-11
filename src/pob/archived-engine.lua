-- PoB 0.6.0 computes Blood Magic's Life cost from the Mana entry in the same
-- table. LuaJIT hash order can visit Life first and produce a free attack.
-- Apply the explicit order used by later PoB releases to this pass alone.
return function(moduleDir)
    local nativeLoad = loadfile
    function loadfile(path)
        if path ~= "Modules/CalcOffence.lua" then return nativeLoad(path) end
        local file = assert(io.open(path, "rb"))
        local source = file:read("*a")
        file:close()
        local ordered = [[for _, resource in ipairs({"Mana","Life","ES","Soul","Rage","ManaPercent","LifePercent","ManaPerMinute","LifePerMinute","ManaPercentPerMinute","LifePercentPerMinute","ESPerMinute","ESPercentPerMinute"}) do
            local val = costs[resource] ]]
        local replaced, count = source:gsub("for resource, val in pairs%(costs%) do", ordered, 1)
        assert(count == 1, "Unrecognised archived resource calculation")
        return loadstring(replaced, "@" .. path)
    end
    dofile(moduleDir .. "/headless.lua")
    -- Every build import constructs a new CalcsTab and loads CalcOffence again.
    -- This archived worker exits after one benchmark.
end
