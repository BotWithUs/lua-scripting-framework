-- botwithus.component_node -- typed interface components: a node you can read, walk and click.
--
--   local button = game:component_node(1477, 25)          -- one component, or nil
--   if button and button:is_visible_global() then button:interact("Open") end
--   local tree = game:component_tree(1473)                -- a whole interface, one round trip
--   for _, child in ipairs(tree:node(1473, 5):children()) do print(child.sub, child.item_id) end
--
-- A NODE IS THE AGENT'S COMPONENT MAP with methods on it, so its data are plain fields:
-- node.iface, comp, sub, type, category, x, y, w, h, raw_x .. raw_h, x_pos_mode .. y_size_mode,
-- abs_screen_pos, text, hidden, sprite_id, item_id, item_amount, triggers ({ {type, script_id} }),
-- visible, visible_global, slot_flags, parent_global, scrollable, scroll_x .. scroll_h, and in a
-- tree `parent`. pairs(node) walks those fields only. node.raw_type is another name for
-- node.type, and node.parent_index for node.parent (-1 outside a tree).
--
-- Everything else is a METHOD and needs its colon: `node:is_hidden()`. `if node.is_hidden` tests
-- the function and is always true. So is `if node.hidden`: hidden is 0 or 1, and 0 is true in Lua.
--
-- ATTACHED nodes come from a tree or a query: parent_node, children and descendants read the tree
-- already in memory. DETACHED nodes come from component_node, component_nodes and
-- component_node_at: they have no parent_node, and children / descendants cost one
-- get_interface_tree each. A tree is a snapshot of one moment, so do not keep one across ticks.
--
-- ERRORS. A read the agent refuses or does not answer is nil, code, as for every component read.
-- A click that found no such option is false with nothing queued. A bad argument (op 11, a click
-- on a component that does not exist) raises.

local Actions = require("botwithus.actions")
local Components = require("botwithus.components")

local M = {}

-- The agent answers at most this many components in one get_components and drops the rest.
M.MAX_BATCH = 64
M.MIN_OP, M.MAX_OP = 1, 10

local NONE = -1
local U32_MASK = 0xFFFFFFFF
local OPS_NOT_FOUND = "get_component_ops: not_found"

-- The stable component categories (a node's `category`). A code outside this table reads as
-- UNKNOWN from node:kind(); node.category keeps the number.
M.Category = {
  UNKNOWN = 0, LAYER = 1, BOX = 2, TEXT = 3, SPRITE = 4, MODEL = 5, BUTTON = 6, DIVIDER = 7,
  LIST = 8, INPUT = 9, COMBO = 10, MEDIA = 11, TOOLTIP = 12, CRM_VIEW = 13, TABLE = 14,
  CUTSCENE = 15,
}

local KNOWN_CATEGORY = {}
for _, code in pairs(M.Category) do KNOWN_CATEGORY[code] = true end

-- Ops ------------------------------------------------------------------------------------------

-- The live menu of a node: { mask, ops = { {op, name, transmits}, ... } } in op order.
local Ops = {}
Ops.__index = Ops

-- The number of the op listed as `name` (ignoring case, the whole name), or nil.
function Ops:op_named(name)
  if name == nil then return nil end
  local wanted = name:lower()
  for _, o in ipairs(self.ops) do
    if o.name:lower() == wanted then return o.op end
  end
  return nil
end

-- Whether op `op` reaches the server (its mask bit); false outside 1..10. A listed op that does
-- not transmit runs client-side script only.
function Ops:is_transmitting(op)
  if op < M.MIN_OP or op > M.MAX_OP then return false end
  return (self.mask & (1 << op)) ~= 0
end

-- The option names, in op order.
function Ops:names()
  local out = {}
  for i, o in ipairs(self.ops) do out[i] = o.name end
  return out
end

-- An ops value from a get_component_ops reply; anything but a table is no ops.
function M.ops_value(reply)
  if type(reply) ~= "table" then reply = {} end
  return setmetatable({ mask = reply.mask or 0, ops = reply.ops or {} }, Ops)
end

-- Node -----------------------------------------------------------------------------------------

local Node = {}

-- What an absent field reads as. The agent sends every field; an older one lacks the visibility
-- and scroll keys, which normalize() handles.
local FIELD_DEFAULTS = {
  iface = NONE, comp = NONE, sub = NONE, type = NONE, category = NONE,
  x = 0, y = 0, w = 0, h = 0, raw_x = 0, raw_y = 0, raw_w = 0, raw_h = 0,
  x_pos_mode = 0, y_pos_mode = 0, x_size_mode = 0, y_size_mode = 0, abs_screen_pos = 0,
  text = "", hidden = NONE, sprite_id = NONE, item_id = NONE, item_amount = 0,
  slot_flags = NONE, parent_global = NONE,
}

-- Fill in what the map lacks, in place. With either visibility key missing, `hidden` is the only
-- answer the agent gave, so both read from it. A component that does not scroll has zeros.
local function normalize(map)
  for field, default in pairs(FIELD_DEFAULTS) do
    if map[field] == nil then map[field] = default end
  end
  map.triggers = map.triggers or {}
  if map.visible == nil or map.visible_global == nil then
    local shown = map.hidden ~= 1
    map.visible, map.visible_global, map.slot_flags = shown, shown, NONE
  end
  if not map.scrollable then
    map.scrollable = false
    map.scroll_x, map.scroll_y, map.scroll_w, map.scroll_h = 0, 0, 0, 0
  end
  return map
end

local function node_index(node, key)
  if key == "raw_type" then return rawget(node, "type") end
  if key == "parent_index" then return rawget(node, "parent") or NONE end
  return Node[key]
end

-- The metatable the nodes of one tree (or one detached read) share. It carries what a node needs
-- besides its fields, so pairs(node) never shows it.
local function node_meta(game, tree)
  return { __name = "ComponentNode", __index = node_index, game = game, tree = tree }
end

local function game_of(node) return getmetatable(node).game end
local function tree_of(node) return getmetatable(node).tree end

-- False only for a component that component_nodes did not find: it keeps its place, iface -1.
function Node:exists() return self.iface ~= NONE end

-- The category as one of M.Category, UNKNOWN for a code this framework does not know.
function Node:kind()
  return KNOWN_CATEGORY[self.category] and self.category or M.Category.UNKNOWN
end

-- Hidden / visible by its OWN flag: a visible component under a hidden parent is not on screen.
function Node:is_hidden() return self.hidden == 1 end
function Node:is_visible() return self.visible == true end
-- On screen: it and every parent are visible.
function Node:is_visible_global() return self.visible_global == true end
-- True only for a layer, the one category that scrolls.
function Node:is_scrollable() return self.scrollable == true end

-- The parent the client walks next, as { iface, comp, sub = -1 }, or nil at a root. It works on a
-- detached node and crosses from a mounted interface into its host.
function Node:parent_ref()
  if self.parent_global == NONE then return nil end
  local iface, comp = Components.unpack(self.parent_global & U32_MASK)
  return { iface = iface, comp = comp, sub = NONE }
end

-- The parent in this node's tree: nil at the tree's root and for a detached node.
function Node:parent_node()
  local tree = tree_of(self)
  if tree == nil then return nil end
  return tree.nodes[self.parent_index + 1]
end

function Node:is_root() return self:parent_node() == nil end

-- This node in a tree: itself when attached. A detached one is looked up in a freshly read tree
-- (nil when it is gone; nil, code on a refusal). get_interface_tree takes no sub, so for a slot
-- or a dynamic child the tree is its container's, where the node is not the root.
local function in_tree(node)
  if tree_of(node) then return node end
  if not node:exists() then return nil end
  local tree, code = M.tree(game_of(node), node.iface, node.comp)
  if tree == nil then return nil, code end
  if node.sub < 0 then return tree:root() end
  for _, n in ipairs(tree.nodes) do
    if n.iface == node.iface and n.comp == node.comp and n.sub == node.sub then return n end
  end
  return nil
end

-- The direct children. Nothing is sent for an attached node; one get_interface_tree for a
-- detached one.
function Node:children()
  local node, code = in_tree(self)
  if node then return tree_of(node):children_of(node) end
  if code ~= nil then return nil, code end
  return {}
end

-- Every node below this one, depth-first, each parent before its children. Costs as :children.
function Node:descendants()
  local node, code = in_tree(self)
  if node then return tree_of(node):descendants_of(node) end
  if code ~= nil then return nil, code end
  return {}
end

-- The live menu (get_component_ops, with this node's sub). A component that is gone has no ops;
-- any other refusal is nil, code.
function Node:ops()
  if not self:exists() then return M.ops_value(nil) end
  local reply, code = game_of(self):component_ops(self.iface, self.comp, self.sub)
  if reply == nil and code ~= OPS_NOT_FOUND then
    return nil, code or "get_component_ops: no reply"
  end
  return M.ops_value(reply)
end

function Node:options()
  local ops, code = self:ops()
  if ops == nil then return nil, code end
  return ops:names()
end

function Node:has_option(option)
  local ops, code = self:ops()
  if ops == nil then return nil, code end
  return ops:op_named(option) ~= nil
end

local function require_exists(node, what)
  if not node:exists() then
    error("botwithus: " .. what .. " on a component that does not exist", 3)
  end
end

-- Click op `op` (1..10), with this node's own sub. Returns what game:do_action returns: true, or
-- false and the host's error.
function Node:interact_op(op)
  if math.type(op) ~= "integer" or op < M.MIN_OP or op > M.MAX_OP then
    error(("botwithus: op must be an integer in %d..%d, got %s")
      :format(M.MIN_OP, M.MAX_OP, tostring(op)), 2)
  end
  require_exists(self, "interact_op")
  return game_of(self):do_action(Actions.component_click(self.iface, self.comp, op, self.sub))
end

-- Click the option the menu lists as `option` (ignoring case, the whole name). False, with
-- nothing queued, when it lists none.
function Node:interact(option)
  local ops, code = self:ops()
  if ops == nil then return nil, code end
  local op = ops:op_named(option)
  if op == nil then return false end
  return self:interact_op(op)
end

-- Choose this component as a dialogue option. The server ignores a plain click on one.
function Node:select_dialog_option()
  require_exists(self, "select_dialog_option")
  return game_of(self):do_action(Actions.dialogue_option(self.iface, self.comp))
end

-- Drag this component onto `target`, a node or a { iface, comp[, sub] } such as Target.ref gives.
function Node:drag_onto(target)
  require_exists(self, "drag_onto")
  if type(target) ~= "table" or target.comp == nil or (target.iface or NONE) == NONE then
    error("botwithus: drag_onto takes a node or { iface, comp[, sub] } that exists", 2)
  end
  return game_of(self):do_action(Actions.component_drag(self, target))
end

-- Tree -----------------------------------------------------------------------------------------

-- { count, nodes }, as get_interface_tree sends it. `nodes` is breadth-first, the root first.
local Tree = {}

-- The component the tree was read from, or nil when it is not open.
function Tree:root() return self.nodes[1] end

-- The first node at iface:comp, or nil. The slots of a grid share its comp and come after it.
function Tree:node(iface, comp)
  for _, n in ipairs(self.nodes) do
    if n.iface == iface and n.comp == comp then return n end
  end
  return nil
end

-- The children / descendants of `node`; empty for a node of another tree.
function Tree:children_of(node)
  local kids = getmetatable(self).children[node] or {}
  return table.move(kids, 1, #kids, 1, {})
end

function Tree:descendants_of(node)
  local children, out = getmetatable(self).children, {}
  local function walk(parent)
    for _, child in ipairs(children[parent] or {}) do
      out[#out + 1] = child
      walk(child)
    end
  end
  walk(node)
  return out
end

-- Turn a get_interface_tree reply into a tree, in place, with each node's children indexed once.
function M.wrap_tree(game, reply)
  reply.nodes = reply.nodes or {}
  reply.count = reply.count or #reply.nodes
  local children = {}
  setmetatable(reply, { __name = "ComponentTree", __index = Tree, children = children })
  local meta = node_meta(game, reply)
  for _, map in ipairs(reply.nodes) do setmetatable(normalize(map), meta) end
  for _, node in ipairs(reply.nodes) do
    local parent = node:parent_node()
    if parent then
      children[parent] = children[parent] or {}
      table.insert(children[parent], node)
    end
  end
  return reply
end

-- Reads ----------------------------------------------------------------------------------------

-- The subtree at iface:comp (comp 0, the default: the whole interface), or nil, code on a refusal.
-- An interface that is not open is a tree with no nodes.
function M.tree(game, iface, comp)
  local reply, code = game:interface_tree(iface, comp or 0)
  if reply == nil then return nil, code end
  if type(reply) ~= "table" then return nil, "get_interface_tree: malformed reply" end
  return M.wrap_tree(game, reply)
end

local function detached(game, map, code)
  if map == nil then return nil, code end
  return setmetatable(normalize(map), node_meta(game, nil))
end

-- The component at iface:comp as a detached node, nil when it does not exist, nil, code on a
-- refusal.
function M.get(game, iface, comp)
  return detached(game, game:component(iface, comp))
end

-- The most specific on-screen component at (x, y), in raw SCREEN pixels as the Windows
-- GetCursorPos gives them: the agent converts them to the client's. nil when it finds none.
function M.at(game, x, y)
  return detached(game, game:component_at(x, y))
end

-- `targets` ({ {iface, comp}, ... }, at most 64) in one round trip, in order and one for one: a
-- component that does not exist keeps its place as a node whose :exists() is false. More than 64
-- raises, because the agent would drop the rest without a word. No targets sends nothing.
function M.get_many(game, targets)
  if #targets > M.MAX_BATCH then
    error(("botwithus: component_nodes takes at most %d targets, got %d")
      :format(M.MAX_BATCH, #targets), 3)
  end
  if #targets == 0 then return {} end
  local maps, code = game:components(targets)
  if maps == nil then return nil, code end
  if #maps ~= #targets then
    return nil, ("get_components: %d components for %d targets"):format(#maps, #targets)
  end
  local meta = node_meta(game, nil)
  for _, map in ipairs(maps) do setmetatable(normalize(map), meta) end
  return maps
end

return M
