-- Recent LuaJIT builds only skip "#!" on line one. PoB marks its two
-- entrypoints with "#@" for the desktop launcher.
local nativeDofile = dofile
local function loadEntrypoint(path)
    local file = assert(io.open(path, "rb"))
    local source = file:read("*a")
    file:close()
    return assert(loadstring(source:gsub("^#@[^\n]*", ""), "@" .. path))()
end

arg = {} -- PoB otherwise treats the worker's arguments as desktop import links.
function dofile(path)
    if path == "Launch.lua" then return loadEntrypoint(path) end
    return nativeDofile(path)
end
local readInput = io.read
io.read = function() error(launch.promptMsg or "PoB initialization needs input") end
loadEntrypoint("HeadlessWrapper.lua")
io.read = readInput
dofile = nativeDofile
assert(newBuild, launch.promptMsg or "PoB did not initialize")
