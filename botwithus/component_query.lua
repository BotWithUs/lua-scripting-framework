-- botwithus.component_query -- queries over an interface's live component tree, and a
-- component's own menu ops and option clicks (the Java host's ComponentQuery and ComponentNode
-- ops / options / hasOption / interact).
--
--   local CQ = require("botwithus.component_query")
--   local button = CQ.new(game, 11):with_option("Deposit Carried Items"):first()
--   if button then button:interact("Deposit Carried Items") end
--   local logs = CQ.new(game, 1622):with_item_name("logs"):with_item_amount(5, 28):all()
--
-- A query reads the tree once (get_interface_tree on (iface, comp), comp 0 by default: the whole
-- interface) at its first terminal and keeps it, and keeps each node's ops and each item's
-- definition, so a chain of filters costs one round trip per node at most. A node is the
-- component map the agent sends (iface, comp, sub, category, text, sprite_id, item_id,
-- item_amount, triggers, visible_global, ...) plus `parent`, the 0-based index of its parent, and
-- has the methods of botwithus.component_node (node:children(), node:interact(option), ...).
--
-- Options come from the client's live menu (get_component_ops), matched ignoring case, and a
-- click sends the op the client lists under that name with the node's own sub id. An interface
-- that is not open has no tree: every terminal then reads empty.

local Actions = require("botwithus.actions")
local ComponentNode = require("botwithus.component_node")
local Definitions = require("botwithus.definitions")
local Gameval = require("botwithus.gameval")

local CQ = {}
CQ.__index = CQ

-- Component categories (the node's `category`): CQ.UNKNOWN, CQ.LAYER, CQ.BOX, CQ.TEXT, CQ.SPRITE,
-- CQ.MODEL, CQ.BUTTON, CQ.DIVIDER, CQ.LIST, CQ.INPUT, CQ.COMBO, CQ.MEDIA, CQ.TOOLTIP, CQ.CRM_VIEW,
-- CQ.TABLE and CQ.CUTSCENE.
for name, code in pairs(ComponentNode.Category) do CQ[name] = code end
local NO_ITEM = -1
local DEFAULT_OP = 1

-- Node ops -------------------------------------------------------------------------------------
-- These take any table with iface, comp and sub. A node has the same as methods, which also tell a
-- failed read (nil, code) from an empty menu.

-- { mask, ops = { {op, name, transmits}, ... } } for a node, or an empty set when the agent
-- refuses (the component is not open).
function CQ.ops(game, node)
  return ComponentNode.ops_value((game:component_ops(node.iface, node.comp, node.sub)))
end

-- The op listed as `name` (ignoring case) in an ops set, or nil.
function CQ.op_named(ops, name)
  return ComponentNode.ops_value(ops):op_named(name)
end

-- Whether op `op` (1..10) transmits to the server (its mask bit).
function CQ.is_transmitting(ops, op)
  return ComponentNode.ops_value(ops):is_transmitting(op)
end

-- A node's option names, in menu order.
function CQ.options(game, node)
  local out = {}
  for i, o in ipairs(CQ.ops(game, node).ops) do out[i] = o.name end
  return out
end

function CQ.has_option(game, node, option)
  return CQ.op_named(CQ.ops(game, node), option) ~= nil
end

-- Click `option` on a node, with its own sub id. False (nothing sent) when its menu lists no
-- such option.
function CQ.interact(game, node, option)
  local op = CQ.op_named(CQ.ops(game, node), option)
  if op == nil then return false end
  game:do_action(Actions.component_click(node.iface, node.comp, op, node.sub))
  return true
end

-- The query ------------------------------------------------------------------------------------

-- A query over the subtree at (iface, comp); comp 0 (the default) is the whole interface.
function CQ.new(game, iface, comp)
  return setmetatable({ _game = game, _iface = iface, _comp = comp or 0, _preds = {},
                        _limit = math.huge, _ops = {}, _ops_code = {}, _items = {} }, CQ)
end

-- Add a predicate. Unlike entity queries, a component query is built up in place, as the Java
-- host's is: it keeps its tree and its ops between terminals.
function CQ:filter(pred)
  self._preds[#self._preds + 1] = pred
  return self
end

-- The tree, read once: { count, nodes } as get_interface_tree sends it, with :root() and
-- :node(iface, comp). It has no nodes when the interface is not open or the read failed.
function CQ:tree()
  if self._tree == nil then
    local tree, code = ComponentNode.tree(self._game, self._iface, self._comp)
    self._tree_code = code
    self._tree = tree or ComponentNode.wrap_tree(self._game, { count = 0, nodes = {} })
  end
  return self._tree
end

-- The root node of the tree (whatever the filters), or nil when there is none.
function CQ:root() return self:tree():root() end

-- A node's ops, read once: an empty set, code when the read failed.
function CQ:_ops_of(node)
  local key = node.iface .. ":" .. node.comp .. ":" .. tostring(node.sub)
  if self._ops[key] == nil then
    local ops, code = node:ops()
    self._ops[key], self._ops_code[key] = ops or ComponentNode.ops_value(nil), code
  end
  return self._ops[key], self._ops_code[key]
end

function CQ:_item_of(node)
  local id = node.item_id
  if id == nil or id == NO_ITEM then return nil end
  local hit = self._items[id]
  if hit == nil then
    local ok, def = pcall(Definitions.item, id)
    hit = ok and def or false
    self._items[id] = hit
  end
  return hit or nil
end

function CQ:with_id(comp) return self:filter(function(n) return n.comp == comp end) end
function CQ:of_category(...)
  local set = {}
  for _, c in ipairs({ ... }) do set[c] = true end
  return self:filter(function(n) return set[n.category] == true end)
end
CQ.with_type = CQ.of_category

-- Nodes whose :kind() is any of `...`. Unlike of_category, CQ.UNKNOWN also matches every category
-- code this framework does not know.
function CQ:with_kind(...)
  local set = {}
  for _, k in ipairs({ ... }) do set[k] = true end
  return self:filter(function(n) return set[n:kind()] == true end)
end

-- Nodes that are any of the named components ("BANK__BANK_INV_BUTTON"), by interface AND
-- component. Names are resolved now (botwithus.gameval); one that does not resolve is left out,
-- and when none does the query matches nothing.
function CQ:with_gameval(...)
  local wanted = {}
  for _, name in ipairs({ ... }) do
    local iface, comp = Gameval.component(name)
    if iface ~= nil then wanted[Gameval.pack(iface, comp)] = true end
  end
  return self:filter(function(n) return wanted[Gameval.pack(n.iface, n.comp)] == true end)
end

-- Text equal to `text`, ignoring case.
function CQ:with_text(text)
  return self:filter(function(n) return (n.text or ""):lower() == text:lower() end)
end
function CQ:containing_text(needle)
  local lower = needle:lower()
  return self:filter(function(n) return (n.text or ""):lower():find(lower, 1, true) ~= nil end)
end
-- Text matching the Lua pattern as a whole.
function CQ:text_matching(pattern)
  local p = "^" .. pattern:gsub("^%^", ""):gsub("%$$", "") .. "$"
  return self:filter(function(n) return (n.text or ""):find(p) ~= nil end)
end
function CQ:with_sprite_id(id) return self:filter(function(n) return n.sprite_id == id end) end
function CQ:with_item_id(id) return self:filter(function(n) return n.item_id == id end) end

-- Nodes whose live menu lists any of `...`.
function CQ:with_option(...)
  local options = { ... }
  if #options == 0 then return self:filter(function() return false end) end
  return self:filter(function(n)
    local ops = self:_ops_of(n)
    for _, o in ipairs(options) do
      if CQ.op_named(ops, o) then return true end
    end
    return false
  end)
end

-- Nodes whose op 1 transmits (the Java host's "has a default option").
function CQ:has_default_option()
  return self:filter(function(n) return CQ.is_transmitting(self:_ops_of(n), DEFAULT_OP) end)
end

-- Nodes holding an item whose name contains `name` (ignoring case), or, with `is_pattern`,
-- whose name the Lua pattern finds.
function CQ:with_item_name(name, is_pattern)
  local needle = is_pattern and name or name:lower()
  return self:filter(function(n)
    local def = self:_item_of(n)
    if def == nil or def.name == nil then return false end
    if is_pattern then return def.name:find(needle) ~= nil end
    return def.name:lower():find(needle, 1, true) ~= nil
  end)
end

function CQ:with_item_category(category)
  return self:filter(function(n)
    local def = self:_item_of(n)
    return def ~= nil and def.category == category
  end)
end

function CQ:with_item_amount(min, max)
  return self:filter(function(n)
    return n.item_id ~= nil and n.item_id ~= NO_ITEM and n.item_amount >= min and n.item_amount <= max
  end)
end

-- On screen (the node and every parent visible), or not.
function CQ:visible() return self:filter(function(n) return n:is_visible_global() end) end
function CQ:hidden() return self:filter(function(n) return not n:is_visible_global() end) end

function CQ:limit(max)
  self._limit = math.max(0, max)
  return self
end

local function matches(query, node)
  for _, p in ipairs(query._preds) do
    if not p(node) then return false end
  end
  return true
end

-- Terminals.
function CQ:all()
  local out = {}
  for _, n in ipairs(self:tree().nodes) do
    if #out >= self._limit then break end
    if matches(self, n) then out[#out + 1] = n end
  end
  return out
end

function CQ:first() return self:all()[1] end
function CQ:count() return #self:all() end
function CQ:exists() return self:first() ~= nil end

-- Click `option` on the first matching node that lists it. False with nothing queued when none
-- does; nil, code when the tree or a menu could not be read.
function CQ:interact_first(option)
  local nodes = self:tree().nodes
  if self._tree_code ~= nil then return nil, self._tree_code end
  for _, n in ipairs(nodes) do
    if matches(self, n) then
      local ops, code = self:_ops_of(n)
      if code ~= nil then return nil, code end
      local op = ops:op_named(option)
      if op ~= nil then return n:interact_op(op) end
    end
  end
  return false
end

-- Tree navigation: the children and descendants of a node of this query's tree. The same as
-- node:children() and node:descendants(); empty for a node of another tree.
function CQ:children(node) return self:tree():children_of(node) end
function CQ:descendants(node) return self:tree():descendants_of(node) end

-- The node at (iface, comp) with no sub (or sub -1), or nil.
function CQ:node(iface, comp)
  for _, n in ipairs(self:tree().nodes) do
    if n.iface == iface and n.comp == comp and (n.sub == nil or n.sub < 0) then return n end
  end
  return nil
end

return CQ
