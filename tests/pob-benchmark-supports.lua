-- Run in vendor/pob/src with the same LUA_PATH and LUA_CPATH as build.lua.
-- This exercises the search on the bundled engineering fixture. It supplies no
-- player benchmark results.
dofile("../../../src/pob/headless.lua")
local supports = dofile("../../../src/pob/benchmark-supports.lua")
local file = assert(io.open("../../../examples/leap-slam-defense.xml", "rb"))
loadBuildFromXML(file:read("*a"), "Support search test")
file:close()

local function calculate()
    build.configTab:BuildModList()
    wipeGlobalCache()
    build.calcsTab:BuildOutput()
    assert(not launch.promptMsg, launch.promptMsg)
end

local function savedSkills()
    local node = { elem = "Skills" }
    build.skillsTab:Save(node)
    return assert(common.xml.ComposeXML(node))
end

-- Make both the active skill set and Leap Slam group non-default. Keep the
-- original skill set and a disabled link as sentinels for accidental edits.
local tab = build.skillsTab
local original = tab.socketGroupList[1].gemList[3]
local alternate = tab:CopySkillSet(tab.activeSkillSetId, "Alternate")
tab:SetActiveSkillSet(alternate.id)
local groups = tab.socketGroupList
groups[1], groups[2] = groups[2], groups[1]
build.mainSocketGroup, build.calcsTab.input.skill_number = 2, 2
local leap = groups[2]
local disabled = { gemId = original.gemId, level = 1, quality = 0, enabled = false, count = 1 }
table.insert(leap.gemList, disabled)
tab:ProcessSocketGroup(leap)
tab:UpdateGlobalGemCountAssignments()
calculate()

local baseline = savedSkills()
local before = build.calcsTab.mainOutput.TotalDPS
local expectedNames = {}
for i, gem in ipairs(leap.gemList) do expectedNames[i] = gem.nameSpec end
local result = supports.challenge(build, calculate, function(candidate, index, from, to)
    assert(candidate == build and tab.socketGroupList[build.mainSocketGroup] == leap)
    assert(index == 2 or index == 3)
    assert(from == expectedNames[index] and to == leap.gemList[index].nameSpec and from ~= to)
    assert(#leap.gemList == 4 and leap.gemList[4] == disabled)
    return false, "test exclusion"
end)
assert(result.status == "unchanged" and result.evaluated > 1 and result.eligible == 0)
assert(result.rejected["test exclusion"] == result.evaluated)
assert(savedSkills() == baseline and math.abs(build.calcsTab.mainOutput.TotalDPS - before) < 0.00001)

local ok, err = pcall(supports.challenge, build, calculate, function() error("test callback failure") end)
assert(not ok and tostring(err):find("test callback failure", 1, true))
assert(savedSkills() == baseline and math.abs(build.calcsTab.mainOutput.TotalDPS - before) < 0.00001)

result = supports.challenge(build, calculate)
assert(result.status == "improved" and result.candidateDps > before)
local change = result.changes[1]
assert(#result.changes == 1 and change.toTier <= change.fromTier)
assert(original == tab.skillSets[1].socketGroupList[1].gemList[3] and original.nameSpec == "Heavy Swing")
assert(leap.gemList[4] == disabled and not disabled.enabled)
assert(not supports.constraint(build))
local utility = groups[1]
utility.gemList[3].gemId = utility.gemList[2].gemId
tab:ProcessSocketGroup(utility)
calculate()
assert(supports.constraint(build):find("inactive", 1, true))

-- The historical engine includes the already-capped timed and instant leech
-- in LifeLeechRate. The newer engine exposes that combined rate as *RateTotal.
local costs = { LifeCost = 30, Speed = 2, LifeRegenRecovery = 5,
    LifeOnHitRate = 3, LifeLeechRate = 40, LifeLeechInstantRate = 10 }
assert(supports.resources(costs).lifeShortfallPerSecond == 12)
costs.LifeLeechRateTotal = 50
assert(supports.resources(costs).lifeShortfallPerSecond == 2)
print("Support challenger tests passed")
