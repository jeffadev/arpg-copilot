-- Run from vendor/pob/src using the same LUA_PATH and LUA_CPATH as build.lua:
-- luajit ../../../tests/pob-loadout.lua
dofile("../../../src/pob/headless.lua")
local loadout = dofile("../../../src/pob/loadout.lua")
local options = { level = 65, weapon = "shield", priority = "balanced" }

local function calculate()
    build.configTab:BuildModList()
    wipeGlobalCache()
    build.calcsTab:BuildOutput()
end

newBuild()
build.spec:SelectClass(build.spec.tree.classNameMap.Warrior)
build.characterLevel = options.level
build.characterLevelAutoMode = false
loadout.apply(build, options, "tempo")
calculate()
local xml = assert(build:SaveDB("loadout validation"))
local checks = loadout.validate(build, options)
assert(checks.supportVariant == "tempo" and checks.attributes.Dex.required == 5)

local function rejects(edit, message)
    loadBuildFromXML(xml, "loadout validation")
    edit()
    calculate()
    local ok, err = pcall(loadout.validate, build, options)
    assert(not ok and tostring(err):find(message, 1, true), tostring(err))
end

-- PoB can still produce attack DPS after silently dropping a support or
-- reserving more Spirit than the character has.
rejects(function()
    build.skillsTab.socketGroupList[build.mainSocketGroup].gemList[3].enabled = false
end, "Invalid gem")

rejects(function()
    for _, quest in ipairs(build.data.questRewards) do
        if quest.Stat and quest.Stat:find("to Spirit", 1, true) then
            build.configTab.input["quest" .. quest.Description .. quest.Area .. quest.Info] = false
        end
    end
end, "Insufficient Spirit")

rejects(function()
    build.skillsTab.socketGroupList[build.mainSocketGroup].gemList[1].level = 20
end, "requires level 90")

rejects(function()
    build.configTab.input.customMods = "-100 to Dexterity"
end, "requires 5 Dex")

rejects(function()
    build.itemsTab.slots["Weapon 1"]:SetSelItemId(0)
end, "Missing equipped item")
