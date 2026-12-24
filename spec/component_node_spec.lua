-- spec/component_node_spec.lua -- typed component nodes and trees (botwithus.component_node), the
-- query additions, and the drag action, over the fake bwu surface. The Python framework's
-- tests/test_component_node.py pins the same cases with the same values, so the two frontends
-- cannot drift apart. Each test names what would count as a failure.

local S = require("spec.l2_support")
local fake_bwu = require("spec.fake_bwu")
local bot = require("botwithus")
local CQ = require("botwithus.component_query")
local G = require("botwithus.gameval")
local Actions = require("botwithus.actions")
local Target = require("botwithus.target")
local Category = bot.ComponentCategory

local T = {}

-- One whole component map as the agent sends it, every value different from its default and from
-- its neighbours.
local function full_map(over)
  local m = {
    iface = 1473, comp = 5, sub = 7, type = 21, category = 5, x = 101, y = 102, w = 103, h = 104,
    raw_x = 105, raw_y = 106, raw_w = 107, raw_h = 108, x_pos_mode = 1, y_pos_mode = 2,
    x_size_mode = 3, y_size_mode = 4, abs_screen_pos = 9, text = "Rune", hidden = 0,
    sprite_id = 110, item_id = 1147, item_amount = 12,
    triggers = { { type = 10, script_id = 8001 }, { type = 3, script_id = 8002 } },
    visible = true, visible_global = false, slot_flags = 0, parent_global = (1477 << 16) | 25,
    scrollable = true, scroll_x = 111, scroll_y = 112, scroll_w = 113, scroll_h = 114,
  }
  for k, v in pairs(over or {}) do m[k] = v end
  return m
end

local function map(iface, comp, parent, over)
  local m = full_map({ iface = iface, comp = comp, sub = -1, parent = parent, text = "",
                       visible_global = true, item_id = -1, triggers = {} })
  for k, v in pairs(over or {}) do m[k] = v end
  return m
end

-- 0: root (900:0)
-- 1:   900:1          2:   900:2 (a grid)
-- 3:     901:4 (mounted under 900:1)
-- 4:     900:2[0]     5:     900:2[1]
-- 6:       900:7 (under the slot 900:2[1])
local function tree_reply()
  return { count = 7, nodes = {
    map(900, 0, -1), map(900, 1, 0), map(900, 2, 0), map(901, 4, 1),
    map(900, 2, 2, { sub = 0 }), map(900, 2, 2, { sub = 1 }), map(900, 7, 5, { category = 77 }),
  } }
end

local function attach(rpc)
  return S.attach({ rpc = rpc })
end

local function calls(method)
  local n = 0
  for _, c in ipairs(bwu._abi5.rpc_calls) do
    if method == nil or c.method == method then n = n + 1 end
  end
  return n
end

-- "comp:sub" of each node, joined.
local function ids(nodes)
  local out = {}
  for i, n in ipairs(nodes) do out[i] = n.comp .. ":" .. n.sub end
  return table.concat(out, " ")
end

local function action(a) return a.id .. "," .. a.p1 .. "," .. a.p2 .. "," .. a.p3 end

-- Fields ----------------------------------------------------------------------------------------

-- Failure: a field dropped or renamed, or a method leaking into pairs().
T["component node: every field of a full map, and pairs() sees only fields"] = function(assert_)
  local game = attach({ get_component = function() return full_map() end })
  local node = game:component_node(1473, 5)
  local want, seen = full_map(), 0
  for k, v in pairs(want) do
    if k ~= "triggers" then assert_(node[k] == v, k .. " = " .. tostring(node[k])) end
  end
  for k in pairs(node) do
    assert_(want[k] ~= nil, "unexpected key " .. tostring(k))
    seen = seen + 1
  end
  assert_(seen == 33, "33 wire fields: " .. seen)
  assert_(#node.triggers == 2 and node.triggers[2].type == 3 and node.triggers[2].script_id == 8002, "triggers")
  assert_(node.raw_type == 21 and node.parent_index == -1, "raw_type, parent_index")
  assert_(node:exists() and node:kind() == Category.MODEL, "exists, kind")
  assert_(not node:is_hidden() and node:is_visible() and not node:is_visible_global(), "own flag vs on screen")
  assert_(node:is_scrollable(), "scrollable")
  local p = node:parent_ref()
  assert_(p.iface == 1477 and p.comp == 25 and p.sub == -1, "parent_ref")
end

-- Failure: a method named like a wire field, which rawget would then hide.
T["component node: no method shadows a wire field"] = function(assert_)
  local game = attach({ get_component = function() return {} end })
  local lookup = getmetatable(game:component_node(1, 2)).__index
  for k in pairs(full_map({ parent = 0 })) do
    assert_(lookup({}, k) == nil, k .. " is a method")
  end
  assert_(type(lookup({}, "children")) == "function", "the lookup does find methods")
end

-- Failure: hidden read as a truth value (0 is true in Lua).
T["component node: hidden is 1 only when hidden"] = function(assert_)
  local h = 0
  local game = attach({ get_component = function() return full_map({ hidden = h, visible = h == 0 }) end })
  assert_(game:component_node(1, 2):is_hidden() == false, "0")
  h = 1
  local node = game:component_node(1, 2)
  assert_(node:is_hidden() == true and node:is_visible() == false, "1")
end

T["component node: sixteen categories, an unknown code keeps its number"] = function(assert_)
  local names = { "UNKNOWN", "LAYER", "BOX", "TEXT", "SPRITE", "MODEL", "BUTTON", "DIVIDER", "LIST",
                  "INPUT", "COMBO", "MEDIA", "TOOLTIP", "CRM_VIEW", "TABLE", "CUTSCENE" }
  local code
  local game = attach({ get_component = function() return full_map({ category = code }) end })
  for i, name in ipairs(names) do
    code = i - 1
    assert_(Category[name] == code and CQ[name] == code, name)
    assert_(game:component_node(1, 2):kind() == code, name .. " kind")
  end
  for _, unknown in ipairs({ 16, 77, -1 }) do
    code = unknown
    local node = game:component_node(1, 2)
    assert_(node:kind() == Category.UNKNOWN and node.category == unknown, "unknown " .. unknown)
  end
end

-- Failure: an absent key read as false, so an older agent's components are all off screen.
T["component node: legacy visibility comes from hidden when either key is absent"] = function(assert_)
  local reply
  local game = attach({ get_component = function() return reply end })
  for _, absent in ipairs({ "visible", "visible_global" }) do
    for _, hidden in ipairs({ 0, 1, -1 }) do
      reply = full_map({ hidden = hidden, visible = false, visible_global = false, slot_flags = 1 })
      reply[absent] = nil
      local node = game:component_node(1, 2)
      local shown = hidden ~= 1
      assert_(node:is_visible() == shown and node:is_visible_global() == shown, absent .. hidden)
      assert_(node.visible == shown and node.visible_global == shown and node.slot_flags == -1, "fields")
    end
  end
end

T["component node: scroll fields are zeros when it does not scroll"] = function(assert_)
  local game = attach({ get_component = function() return full_map({ scrollable = false }) end })
  local n = game:component_node(1, 2)
  assert_(not n:is_scrollable() and n.scroll_x == 0 and n.scroll_y == 0 and n.scroll_w == 0
    and n.scroll_h == 0, "zeros")
end

T["component node: parent_ref at a root, and for an interface past 0x7FFF"] = function(assert_)
  local packed = -1
  local game = attach({ get_component = function() return full_map({ parent_global = packed }) end })
  assert_(game:component_node(1, 2):parent_ref() == nil, "root")
  packed = -0x7FFF0000 + 3        -- 0x8001 << 16 | 3 as a signed 32-bit value
  local p = game:component_node(1, 2):parent_ref()
  assert_(p.iface == 0x8001 and p.comp == 3, "unsigned halves")
end

-- Reads -----------------------------------------------------------------------------------------

T["component node: not found is nil, a refusal is nil and its code"] = function(assert_)
  local reply, code = { iface = -1 }, nil
  local rpc = function() return reply, code end
  local game = attach({ get_component = rpc, find_component_at = rpc })
  local node, why = game:component_node(1, 2)
  assert_(node == nil and why == nil, "not found")
  assert_(game:component_node_at(5, 6) == nil, "nothing there")
  reply, code = nil, "rpc timeout"
  node, why = game:component_node(1, 2)
  assert_(node == nil and why == "rpc timeout", "refusal")
end

T["component node: at sends the point as given"] = function(assert_)
  local got
  local game = attach({ find_component_at = function(p) got = p; return full_map() end })
  local node = game:component_node_at(-1900, 640)
  assert_(got.x == -1900 and got.y == 640 and node.comp == 5 and node:parent_node() == nil, "point")
end

-- Failure: the hole dropped, so every later answer lands on the wrong target.
T["component node: a batch keeps order, with a missing one in place"] = function(assert_)
  local sent
  local game = attach({ get_components = function(p)
    sent = p.targets
    return { components = { full_map({ comp = 1 }), { iface = -1, hidden = -1 }, full_map({ comp = 3 }) } }
  end })
  local nodes = game:component_nodes({ { 9, 1 }, { 9, 2 }, { 9, 3 } })
  assert_(#sent == 3 and sent[2][1] == 9 and sent[2][2] == 2, "targets")
  assert_(#nodes == 3 and nodes[1].comp == 1 and nodes[3].comp == 3, "order")
  local hole = nodes[2]
  assert_(hole:exists() == false and hole.iface == -1, "the hole")
  assert_(#hole:options() == 0 and hole:interact("Take") == false, "no options")
  assert_(#hole:children() == 0 and #hole:descendants() == 0, "no children")
  assert_(calls() == 1 and #S.actions() == 0, "a hole asks and sends nothing")
  assert_(S.raises(function() hole:interact_op(1) end, "does not exist"), "interact_op")
  assert_(S.raises(function() hole:select_dialog_option() end, "does not exist"), "dialog")
  assert_(S.raises(function() hole:drag_onto(nodes[1]) end, "does not exist"), "drag from")
  assert_(S.raises(function() nodes[1]:drag_onto(hole) end, "drag_onto"), "drag to")
end

T["component node: 64 targets go, 65 are refused unsent, none sends nothing"] = function(assert_)
  local game = attach({ get_components = function(p)
    local out = {}
    for i, t in ipairs(p.targets) do out[i] = full_map({ iface = t[1], comp = t[2] }) end
    return { components = out }
  end })
  local targets = {}
  for i = 1, 64 do targets[i] = { 9, i } end
  local nodes = game:component_nodes(targets)
  assert_(#nodes == 64 and nodes[64].comp == 64 and calls() == 1, "64")
  targets[65] = { 9, 65 }
  assert_(S.raises(function() game:component_nodes(targets) end, "at most 64"), "65")
  assert_(#game:component_nodes({}) == 0 and calls() == 1, "nothing more was sent")
end

T["component node: a batch answer of another length is refused"] = function(assert_)
  local game = attach({ get_components = function() return { components = { full_map() } } end })
  local nodes, code = game:component_nodes({ { 1, 1 }, { 1, 2 } })
  assert_(nodes == nil and code:find("1 components for 2 targets", 1, true), tostring(code))
end

-- Trees -----------------------------------------------------------------------------------------

-- Failure: a read per step, breadth-first descendants, or parent taken as a 1-based index.
T["component tree: attached navigation is in memory"] = function(assert_)
  local asked
  local game = attach({ get_interface_tree = function(p) asked = p; return tree_reply() end })
  local tree = game:component_tree(900)
  assert_(asked.iface == 900 and asked.comp == 0, "comp 0 by default")
  assert_(tree.count == 7 and #tree.nodes == 7, "count, nodes")
  local root = tree:root()
  assert_(root.comp == 0 and root:is_root() and root:parent_node() == nil, "root")
  assert_(ids(root:children()) == "1:-1 2:-1", ids(root:children()))
  assert_(ids(root:descendants()) == "1:-1 4:-1 2:-1 2:0 2:1 7:-1", ids(root:descendants()))
  local leaf = tree.nodes[7]
  assert_(leaf.parent_index == 5 and leaf:parent_node() == tree.nodes[6], "parent")
  assert_(leaf:parent_node():parent_node():parent_node() == root and not leaf:is_root(), "up to the root")
  assert_(#leaf:children() == 0, "a leaf")
  assert_(tree:node(900, 2) == tree.nodes[3], "node(): the first match, the grid itself")
  assert_(tree:node(901, 4) == tree.nodes[4] and tree:node(900, 4) == nil, "by interface and component")
  assert_(calls() == 1, "one round trip in all")
end

T["component tree: changing a returned list leaves the tree alone"] = function(assert_)
  local game = attach({ get_interface_tree = tree_reply })
  local root = game:component_tree(900):root()
  table.remove(root:children())
  assert_(#root:children() == 2, "a copy")
end

T["component tree: a closed interface is empty, a refusal is nil and its code"] = function(assert_)
  local reply, code = { count = 0, nodes = {} }, nil
  local game = attach({ get_interface_tree = function() return reply, code end })
  local tree = game:component_tree(900, 3)
  assert_(tree.count == 0 and tree:root() == nil and tree:node(900, 3) == nil, "empty")
  reply, code = nil, "rpc timeout"
  local none, why = game:component_tree(900)
  assert_(none == nil and why == "rpc timeout", "refusal")
end

T["component node: a detached node reads its children in one call"] = function(assert_)
  local asked
  local game = attach({ get_component = function() return map(900, 0, nil) end,
                        get_interface_tree = function(p) asked = p; return tree_reply() end })
  local node = game:component_node(900, 0)
  assert_(node:parent_node() == nil and node:is_root() and calls("get_interface_tree") == 0, "detached")
  local kids = node:children()
  assert_(asked.iface == 900 and asked.comp == 0 and ids(kids) == "1:-1 2:-1", "children")
  assert_(calls("get_interface_tree") == 1, "one")
  assert_(ids(kids[2]:children()) == "2:0 2:1" and kids[1]:parent_node().comp == 0, "then attached")
  assert_(calls("get_interface_tree") == 1, "still one")
  assert_(#node:descendants() == 6 and calls("get_interface_tree") == 2, "descendants: one more")
end

-- Failure: the container's children answered for one of its slots (the tree read takes no sub).
T["component node: a detached slot reads its own children, not its container's"] = function(assert_)
  local reply = tree_reply()
  local game = attach({ find_component_at = function() return map(900, 2, nil, { sub = 1 }) end,
                        get_interface_tree = function() return reply end })
  local slot = game:component_node_at(1, 1)
  assert_(ids(slot:children()) == "7:-1", ids(slot:children()))
  reply = { count = 1, nodes = { map(900, 2, -1) } }
  assert_(#slot:children() == 0, "a slot that is gone has none")
end

T["component node: children pass a refusal through"] = function(assert_)
  local game = attach({ get_component = function() return map(900, 0, nil) end,
                        get_interface_tree = function() return nil, "rpc timeout" end })
  local node = game:component_node(900, 0)
  local kids, code = node:children()
  assert_(kids == nil and code == "rpc timeout", "children")
  kids, code = node:descendants()
  assert_(kids == nil and code == "rpc timeout", "descendants")
end

-- Clicks ----------------------------------------------------------------------------------------

local function slot_game(ops)
  return attach({ get_component = function() return full_map() end, get_component_ops = ops })
end

-- Failure: sub -1 sent for a slot, or the list position sent for the op number.
T["component node: clicks by name and by op send the node's own sub"] = function(assert_)
  local game = slot_game(S.ops_handler({ ["1473:5:7"] = { { 2, "Wield" }, { 8, "Drop" }, { 10, "Examine", false } } }))
  local node = game:component_node(1473, 5)
  assert_(table.concat(node:options(), "|") == "Wield|Drop|Examine", "options")
  assert_(node:has_option("dRoP") and not node:has_option("Dro"), "whole name, any case")
  local ops = node:ops()
  assert_(ops:is_transmitting(8) and not ops:is_transmitting(10) and not ops:is_transmitting(0)
    and not ops:is_transmitting(11), "transmitting")
  local packed = (1473 << 16) | 5
  assert_(node:interact("drop") == true, "by name")
  assert_(action(S.actions()[1]) == "57,8,7," .. packed, action(S.actions()[1]))
  assert_(node:interact("Eat") == false and #S.actions() == 1, "not listed: nothing queued")
  assert_(node:interact_op(3) == true and action(S.actions()[2]) == "57,3,7," .. packed, "by op")
  assert_(node:interact_op(10) == true and #S.actions() == 3, "op 10")
  for _, bad in ipairs({ 0, 11, 1.5, "1" }) do
    assert_(S.raises(function() node:interact_op(bad) end, "op must be"), "op " .. tostring(bad))
  end
  assert_(#S.actions() == 3, "nothing queued")
  assert_(node:select_dialog_option() == true, "dialog")
  assert_(action(S.actions()[4]) == "30,0,-1," .. packed, action(S.actions()[4]))
end

-- Failure: a timeout read as "no such option".
T["component node: a gone component has no ops, another refusal is nil and its code"] = function(assert_)
  local code = "get_component_ops: not_found"
  local node = slot_game(function() return nil, code end):component_node(1473, 5)
  assert_(#node:ops().ops == 0 and #node:options() == 0 and node:has_option("Drop") == false, "gone")
  assert_(node:interact("Drop") == false, "gone: false")
  code = "rpc timeout"
  for _, method in ipairs({ "ops", "options", "has_option", "interact" }) do
    local r, why = node[method](node, "Drop")
    assert_(r == nil and why == "rpc timeout", method)
  end
  assert_(#S.actions() == 0, "nothing queued")
end

-- Failure: a sub of -1 not masked in the low half.
T["component drag: both subs packed"] = function(assert_)
  local cases = { { 3, 9, 196617 }, { -1, -1, -1 }, { -1, 4, -65532 }, { 4, -1, 327679 },
                  { 32767, 0, 2147418112 }, { 0, 32767, 32767 }, { 0, 0, 0 } }
  for _, c in ipairs(cases) do
    local a = Actions.component_drag(Target.ref(1473, 5, c[1]), Target.ref(1430, 64, c[2]))
    assert_(a.id == 5001 and a.p1 == ((1473 << 16) | 5) and a.p2 == ((1430 << 16) | 64), "from, to")
    assert_(a.p3 == c[3], c[1] .. " onto " .. c[2] .. ": " .. a.p3)
  end
end

-- Failure: a sub past 32767 sent, which the agent reads as negative: the container, not the slot.
T["component drag: a sub outside -1..32767 is refused, nothing queued"] = function(assert_)
  local game = attach({ get_components = function(p)
    local out = {}
    for i, t in ipairs(p.targets) do out[i] = full_map({ comp = t[2], sub = t[2] }) end
    return { components = out }
  end })
  local top, past, fine = table.unpack(game:component_nodes({ { 9, 32767 }, { 9, 32768 }, { 9, 4 } }))
  assert_(S.raises(function() past:drag_onto(fine) end, "source sub must be"), "source 32768")
  assert_(S.raises(function() fine:drag_onto(past) end, "target sub must be"), "target 32768")
  for _, bad in ipairs({ -2, 1.5 }) do
    assert_(S.raises(function() fine:drag_onto(Target.ref(1, 2, bad)) end, "target sub must be"), "target " .. bad)
  end
  assert_(#S.actions() == 0, "nothing queued")
  assert_(top:drag_onto(fine) == true and fine:drag_onto(top) == true and #S.actions() == 2, "32767")
end

T["component drag: a node onto a node and onto a plain ref"] = function(assert_)
  local game = attach({ get_interface_tree = tree_reply })
  local tree = game:component_tree(900)
  assert_(tree.nodes[5]:drag_onto(tree.nodes[6]) == true, "slot 0 onto slot 1")
  local grid = (900 << 16) | 2
  assert_(action(S.actions()[1]) == ("5001,%d,%d,1"):format(grid, grid), action(S.actions()[1]))
  tree.nodes[2]:drag_onto({ iface = 1430, comp = 64 })
  assert_(action(S.actions()[2]) == ("5001,%d,%d,-1"):format((900 << 16) | 1, (1430 << 16) | 64),
    action(S.actions()[2]))
end

-- Queries ---------------------------------------------------------------------------------------

T["component query: typed nodes, tree and root, one fetch"] = function(assert_)
  local game = attach({ get_interface_tree = tree_reply })
  local q = CQ.new(game, 900):with_id(7)
  local leaf = q:first()
  assert_(leaf:parent_node().sub == 1 and leaf.category == 77, "a node with its methods")
  assert_(q:root().comp == 0 and q:tree():node(901, 4) ~= nil, "root and tree ignore the filters")
  assert_(ids(q:children(q:root())) == ids(q:root():children()), "children agree")
  assert_(ids(q:descendants(q:root())) == "1:-1 4:-1 2:-1 2:0 2:1 7:-1", "descendants")
  assert_(#q:children(map(900, 0, -1)) == 0, "a node of no tree has none here")
  assert_(calls() == 1, "one fetch")
end

T["component query: with_kind takes an unknown code as UNKNOWN"] = function(assert_)
  local game = attach({ get_interface_tree = tree_reply })
  assert_(ids(CQ.new(game, 900):with_kind(CQ.UNKNOWN):all()) == "7:-1", "unknown")
  assert_(CQ.new(game, 900):with_kind(CQ.UNKNOWN, CQ.MODEL):count() == 7, "any of")
  assert_(CQ.new(game, 900):of_category(CQ.UNKNOWN):count() == 0, "the raw code is 77")
end

-- Failure: the component half matched alone (901:4 is mounted in this tree), or a name that does
-- not resolve widening the result.
T["component query: with_gameval matches interface and component, unresolved names excluded"] = function(assert_)
  local game = attach({ get_interface_tree = tree_reply })
  fake_bwu.install_abi8(bwu, { gamevals = { component = {
    HOST__BUTTON = (900 << 16) | 1, HOST__OTHER = (900 << 16) | 4, MOUNT__TEXT = (901 << 16) | 4 } } })
  G._reset()
  assert_(ids(CQ.new(game, 900):with_gameval("HOST__BUTTON"):all()) == "1:-1", "one")
  assert_(CQ.new(game, 900):with_gameval("HOST__OTHER"):count() == 0, "900:4 is not 901:4")
  assert_(ids(CQ.new(game, 900):with_gameval("HOST__BUTTON", "GONE", "MOUNT__TEXT"):all()) == "1:-1 4:-1", "any of")
  assert_(CQ.new(game, 900):with_gameval("GONE"):count() == 0, "none resolved")
  assert_(CQ.new(game, 900):with_gameval():count() == 0, "no names")
end

T["component query: interact_first clicks the first node that lists the option"] = function(assert_)
  local code = nil
  local handler = S.ops_handler({ ["900:1:-1"] = { { 1, "Open" } }, ["900:2:1"] = { { 4, "Take" } },
                                  ["900:7:-1"] = { { 5, "Take" } } })
  local game = attach({ get_interface_tree = tree_reply, get_component_ops = function(p)
    if code then return nil, code end
    return handler(p)
  end })
  assert_(CQ.new(game, 900):interact_first("take") == true, "clicked")
  assert_(#S.actions() == 1 and action(S.actions()[1]) == "57,4,1," .. ((900 << 16) | 2), "slot 1, op 4")
  assert_(CQ.new(game, 900):with_id(1):interact_first("Take") == false and #S.actions() == 1, "filters hold")
  code = "rpc timeout"
  local r, why = CQ.new(game, 900):interact_first("Take")
  assert_(r == nil and why == "rpc timeout", "a failed read is not a missing option")
end

return T
