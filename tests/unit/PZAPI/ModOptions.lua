-- Test double for Build 42 PZAPI.ModOptions: options keep their defaults; tests may set values.
PZAPI = PZAPI or {}
-- Every text the options screen will show (names, help, descriptions, combo items).
PZAPI_TEXTS = {}
local function text(kind, s) if s then PZAPI_TEXTS[#PZAPI_TEXTS + 1] = { kind = kind, text = s } end end
local function option(id, value)
    return { id = id, value = value, getValue = function(self) return self.value end,
        setValue = function(self, v) self.value = v end, addItem = function(self, label, selected)
            text("combo item", label)
            self.items = (self.items or 0) + 1
            if selected then self.value = self.items end
        end }
end
local Options = {}
function Options:getOption(id) return self.dict[id] end
function Options:addDescription(s) text("description", s) end
function Options:addTickBox(id, name, value, help) text("name", name); text("help", help); local o = option(id, value); self.dict[id] = o; return o end
function Options:addSlider(id, name, _, _, _, value, help) text("name", name); text("help", help); local o = option(id, value); self.dict[id] = o; return o end
function Options:addKeyBind(id, name, key, help) text("name", name); text("help", help); local o = option(id, key); self.dict[id] = o; return o end
function Options:addComboBox(id, name, help) text("name", name); text("help", help); local o = option(id, 1); self.dict[id] = o; return o end
PZAPI.ModOptions = { registry = {} }
function PZAPI.ModOptions:getOptions(id) return self.registry[id] end
function PZAPI.ModOptions:create(id)
    local o = setmetatable({ dict = {} }, { __index = Options })
    self.registry[id] = o
    return o
end
Keyboard = Keyboard or { KEY_INSERT = 210 }
function getKeyName(key) return key == 210 and "INSERT" or ("KEY" .. tostring(key)) end
