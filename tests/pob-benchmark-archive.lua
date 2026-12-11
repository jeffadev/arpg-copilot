-- Run in .cache/pob-0.6.0/src with the worker's LUA_PATH and LUA_CPATH.
local dir = "../../../src/pob"
dofile(dir .. "/archived-engine.lua")(dir)
local supports = dofile(dir .. "/benchmark-supports.lua")
local file = assert(io.open("../../../.cache/benchmarks/early-maps/published.xml", "rb"))
loadBuildFromXML(file:read("*a"), "Published first maps character")
file:close()
for id, node in pairs(build.spec.hashOverrides) do
    if node.isAttribute then
        build.spec.tree:ProcessStats(node)
        build.spec.tree:ProcessStats(build.spec.nodes[id])
    end
end

local function calculate()
    build.configTab:BuildModList()
    wipeGlobalCache()
    build.calcsTab:BuildOutput()
    assert(not launch.promptMsg, launch.promptMsg)
end
calculate()

local original = build.calcsTab.mainOutput
assert(math.abs(original.TotalDPS - 5607.1553155951) < 0.00001)
assert(original.LifeCost == 149 and original.ManaCost == 0 and original.Str == 219)
local result = supports.challenge(build, calculate, function(candidate, _, from)
    local out = candidate.calcsTab.mainOutput
    return from ~= "Reach" and out.AreaOfEffectRadiusMetres >= original.AreaOfEffectRadiusMetres
        and out.Speed >= original.Speed and out.LifeCost * out.Speed <= original.LifeCost * original.Speed
end)
assert(result.status == "improved" and result.changes[1].from == "Clash" and result.changes[1].to == "Fire Infusion")
assert(result.changes[1].toTier == 1 and result.changes[1].fromTier == 3)
assert(result.candidateResources.lifeCost == 124 and result.candidateResources.lifeShortfallPerSecond == 0)
assert(result.baselineResources.lifeLeechPerSecond == original.LifeLeechRate)
assert(result.rejected["PoB loadout warning: supportGemLimitWarning."] > 0)
assert(#result.sourceNotes == 1 and result.sourceNotes[1]:find("Persistence", 1, true))

-- Unlike current PoE 2, Heavy Swing cannot also be used in Leap Slam while
-- the author's Hammer of the Gods uses the only permitted copy.
local leap = build.skillsTab.socketGroupList[build.mainSocketGroup]
leap.gemList[3].gemId = "Metadata/Items/Gems/SkillGemMeleePhysicalDamageSupport"
build.skillsTab:ProcessSocketGroup(leap)
build.skillsTab:UpdateGlobalGemCountAssignments()
calculate()
assert(supports.constraint(build):find("supportGemLimitWarning", 1, true))
print("Archived support challenger tests passed")
