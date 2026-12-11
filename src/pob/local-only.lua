-- Called after PoB initializes and the private XML is read. Both initial import
-- and subsequent recalculations can still read shipped data in PoB's checkout.
local function denied() error("This build requires an unsupported external operation", 2) end
local nativeOpen = io.open
io.open = function(name, mode)
    if mode and mode ~= "r" and mode ~= "rb" then return denied() end
    if type(name) ~= "string" or name:find("..", 1, true) or name:match("^[/\\]") then return denied() end
    return nativeOpen(name, mode)
end
os.execute, os.remove, os.rename, io.popen, OpenURL, LaunchSubScript = denied, denied, denied, denied, denied, denied
main.allowTreeDownload, main.disableDevAutoSave = false, true
