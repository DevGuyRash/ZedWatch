-- Test double for Build 42 PZAPI.ModOptions: options keep their defaults; tests may set values.
PZAPI = PZAPI or {}
local function option(id, value)
    return { id = id, value = value, getValue = function(self) return self.value end,
        setValue = function(self, v) self.value = v end, addItem = function(self, _, selected)
            self.items = (self.items or 0) + 1
            if selected then self.value = self.items end
        end }
end
local Options = {}
function Options:getOption(id) return self.dict[id] end
function Options:addDescription() end
function Options:addTickBox(id, _, value) local o = option(id, value); self.dict[id] = o; return o end
function Options:addSlider(id, _, _, _, _, value) local o = option(id, value); self.dict[id] = o; return o end
function Options:addKeyBind(id, _, key) local o = option(id, key); self.dict[id] = o; return o end
function Options:addComboBox(id) local o = option(id, 1); self.dict[id] = o; return o end
PZAPI.ModOptions = { registry = {} }
function PZAPI.ModOptions:getOptions(id) return self.registry[id] end
function PZAPI.ModOptions:create(id)
    local o = setmetatable({ dict = {} }, { __index = Options })
    self.registry[id] = o
    return o
end
Keyboard = Keyboard or { KEY_INSERT = 210 }
function getKeyName(key) return key == 210 and "INSERT" or ("KEY" .. tostring(key)) end
