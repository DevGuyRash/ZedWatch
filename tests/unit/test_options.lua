local T = require "helper"
require "ZedWatch/Options"

T.case("no option text can break the options screen", function()
    -- The game's translator takes % for a format placeholder (and <br> for a line break):
    -- one in a label stops the options panel from building, in a combo item or description
    -- it fails while the mod loads.
    T.truthy(#PZAPI_TEXTS > 20, "texts recorded: " .. #PZAPI_TEXTS)
    for _, t in ipairs(PZAPI_TEXTS) do
        T.truthy(not t.text:find("%", 1, true), t.kind .. " has a percent sign: " .. t.text)
        T.truthy(not t.text:lower():find("<br>", 1, true), t.kind .. " has a line break tag: " .. t.text)
    end
end)

T.case("combo items fit the closed combo box", function()
    -- About 150 px at the default font: roughly 18 characters.
    for _, t in ipairs(PZAPI_TEXTS) do
        if t.kind == "combo item" then T.truthy(#t.text <= 18, "too long: " .. t.text) end
    end
end)
