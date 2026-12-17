-- spec/api_spec.lua -- unit tests for the Lua API, driven by the fake bwu surface.
-- No game client, no native host. Run via: scripts/test.ps1  (or any lua 5.4 + run.lua)

local fake_bwu = require("spec.fake_bwu")
local Tile     = require("botwithus.tile")
local bot      = require("botwithus")

local T = {}  -- test registry: name -> fn

T["tile chebyshev distance (diagonal == 1)"] = function(assert_)
  local a = Tile.new(3200, 3200, 0)
  assert_(a:distance({ x = 3201, y = 3201, plane = 0 }) == 1, "diagonal step is distance 1")
  assert_(a:distance({ x = 3205, y = 3200, plane = 0 }) == 5, "5 tiles east is 5")
  assert_(a:distance({ x = 3200, y = 3200, plane = 1 }) == math.huge, "other plane is unreachable straight")
end

T["protocol version comes from the surface"] = function(assert_)
  _G.bwu = fake_bwu.new()
  assert_(bot.protocol_version() == 26, "surface reports v26")
end

T["attach refuses a host built for another protocol"] = function(assert_)
  _G.bwu = fake_bwu.new({ protocol_version = 25 })
  local ok, err = pcall(bot.Game.attach)
  assert_(not ok, "attach to a v25 surface must fail")
  assert_(tostring(err):find("built for agent protocol v26", 1, true), "names the framework's protocol: " .. tostring(err))
  assert_(tostring(err):find("speaks v25", 1, true), "names the host's protocol: " .. tostring(err))
  assert_(#_G.bwu._state.attaches == 0, "the native attach is never reached")
end

T["attach refuses a surface with no protocol version"] = function(assert_)
  _G.bwu = fake_bwu.new()
  _G.bwu.PROTOCOL_VERSION = nil
  local ok, err = pcall(bot.Game.attach)
  assert_(not ok and tostring(err):find("speaks vnil", 1, true), "a missing version is refused: " .. tostring(err))
end

T["framework protocol matches the host lockstep value"] = function(assert_)
  assert_(bot.PROTOCOL_VERSION == 26, "framework is written for v26")
  _G.bwu = fake_bwu.new()
  assert_(bot.Game.attach() ~= nil, "a v26 surface attaches")

end

T["game facade decodes self into a Tile"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local me = g:self()
  assert_(getmetatable(me.tile) == Tile, "self.tile is a Tile")
  assert_(tostring(me.tile) == "(3200,3200,0)", "self tile is (3200,3200,0)")
  assert_(me.combat_level == 126, "combat level threads through")
end

T["only server_tick is exposed for pacing; clocks are distinct spaces"] = function(assert_)
  _G.bwu = fake_bwu.new({ tick = 1000 })
  local g = bot.Game.attach()
  local c = g:clocks()
  assert_(c.server_tick ~= c.game_cycle, "server_tick and game_cycle are different numbers")
  assert_(c.publish_seq > c.game_cycle, "publish_seq is its own space, not derived from cycle")
end

T["npc query: of_type + nearest"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local me = g:self()
  local q = bot.npcs(g):of_type(1234)
  assert_(q:count() == 2, "two npcs of type 1234")
  local nearest, d = q:nearest(me.tile)
  assert_(nearest.server_index == 55, "nearest 1234 is #55")
  assert_(d == 1, "nearest is one diagonal step away")
end

T["npc query: within radius is immutable-chainable"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local base = bot.npcs(g):of_type(1234)
  local close = base:within({ x = 3200, y = 3200, plane = 0 }, 2)
  assert_(base:count() == 2, "base query unchanged by chaining")
  assert_(close:count() == 1, "only #55 is within radius 2")
end

T["objects: hidden and deleted rows are dropped"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  -- five rows on the surface, one hidden (0x1) and one deleted (0x4)
  assert_(bot.objects(g):count() == 3, "three visible objects")
  assert_(bot.objects(g):of_type(1276):count() == 1, "only the visible 1276 remains")
end

T["objects: shape and rotation reach the script"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local door = bot.objects(g):of_type(1530):first()
  assert_(door.shape == 0, "wall shape passes through")
  assert_(door.rotation == 3, "rotation passes through")
  local tree = bot.objects(g):of_type(1276):first()
  assert_(tree.shape == 10 and tree.rotation == 1, "each row keeps its own shape/rotation")
end

T["objects: a morph loc keeps its base id and carries the resolved one"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local range = bot.objects(g):of_type(125195):first()
  assert_(range ~= nil, "found by the base id the server sent")
  assert_(range.resolved_id == 125205, "resolved id rides alongside")
  assert_(bot.objects(g):of_type(125205):count() == 0, "of_type matches the base id only")
end

T["players: query + nearest"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  assert_(bot.players(g):count() == 3, "three players")
  local p = bot.players(g):where(function(e) return e.server_index == 1001 end):first()
  assert_(p.combat_level == 90 and p.animation_id == 808, "player fields pass through")
  assert_(p.tile.x == 3210, "tile is a Tile")
  local nearest, d = bot.players(g):nearest({ x = 3209, y = 3200, plane = 0 })
  assert_(nearest.server_index == 1001, "nearest to (3209,3200) is #1001, not #1000")
  assert_(d == 1, "one step away")
end

T["walk_to queues a WALK (id 23, p1 1)"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  g:walk_to(3210, 3212)
  local acts = rawget(_G, "bwu")._state.actions
  assert_(#acts == 1, "one action queued")
  assert_(acts[1].id == 23 and acts[1].p1 == 1, "it's a WALK with p1==1")
  assert_(acts[1].p2 == 3210 and acts[1].p3 == 3212, "target threads through")
end

T["path returns straight-line steps toward the goal"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local steps = g:path(3203, 3202, 0)
  assert_(#steps == 3, "max(|3|,|2|) == 3 steps")
  local last = steps[#steps]
  assert_(last.x == 3203 and last.y == 3202, "final step lands on the goal")
end

T["script lifecycle: on_start/on_loop/on_stop run, paced, bounded"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local seen = { start = 0, loop = 0, stop = 0 }
  bot.run({
    manifest = { name = "T", author = "spec", version = "0" },
    on_start = function() seen.start = seen.start + 1 end,
    on_loop  = function() seen.loop = seen.loop + 1; return 1 end,
    on_stop  = function() seen.stop = seen.stop + 1 end,
  }, { max_iters = 4 })
  assert_(seen.start == 1, "on_start once")
  assert_(seen.loop == 4, "on_loop bounded to 4 iters")
  assert_(seen.stop == 1, "on_stop once")
end

T["walk: executor call forwards goal+radius and reports arrival"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local arrived, err = g:walk(3165, 3486, 0, 3)
  assert_(arrived == true, "walk reports arrival")
  assert_(err == nil, "no error on arrival")
  local walks = rawget(_G, "bwu")._state.walks
  assert_(#walks == 1, "one executor walk issued")
  assert_(walks[1].x == 3165 and walks[1].y == 3486 and walks[1].plane == 0, "goal threads through")
  assert_(walks[1].radius == 3, "radius threads through")
  assert_(g:self().tile:equals({ x = 3165, y = 3486, plane = 0 }), "player ends at the goal")
end

T["walk: non-arrival returns (false, err); cancel reaches the surface"] = function(assert_)
  _G.bwu = fake_bwu.new({ walk_arrives = false })
  local g = bot.Game.attach()
  local arrived, err = g:walk(3165, 3486, 0, 1)
  assert_(arrived == false, "walk reports non-arrival")
  assert_(err ~= nil, "an error message is returned")
  g:walk_cancel()
  assert_(rawget(_G, "bwu")._state.walk_cancelled == true, "walk_cancel reached the surface")
end

T["script stops on negative delay"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local loops = 0
  bot.run({
    manifest = {},
    on_loop = function() loops = loops + 1; return loops >= 2 and -1 or 1 end,
  }, { max_iters = 100 })
  assert_(loops == 2, "returning -1 stopped the loop at 2")
end

T["facing: npc rows carry orientation, compass point and degrees"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local npcs = g:npcs()
  assert_(npcs[1].orientation == 12288 and npcs[1].facing == "EAST", "raw 12288 faces east")
  assert_(npcs[1].facing_degrees == 90, "east is 90 degrees")
  assert_(npcs[2].orientation == -1, "unknown stays -1")
  assert_(npcs[2].facing == nil and npcs[2].facing_degrees == nil, "unknown has no point, no bearing")
end

T["facing: a read-back one unit short is the same facing"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local npc = g:npcs()[3]
  assert_(npc.orientation == 8191, "fixture reads back one short of north")
  assert_(require("botwithus.orientation").is_same_facing(npc.orientation, 8192), "same facing as north")
  assert_(npc.facing == "NORTH", "and it buckets to north")
end

T["facing: self and players carry it too"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  assert_(g:self().facing == "WEST", "self faces west")
  local p = bot.players(g):where(function(e) return e.server_index == 1001 end):first()
  assert_(p.facing == "SOUTH" and p.facing_degrees == 180, "raw 0 is south, 180 degrees")
end

-- Run log (bwu.runlog_*) -------------------------------------------------------------------

local function failing_script(fail_in, at_iteration)
  local s = { manifest = { name = "Crashy", version = "1.2", author = "spec" }, loops = 0 }
  s.on_start = function() if fail_in == "on_start" then error("start broke") end end
  s.on_loop = function()
    s.loops = s.loops + 1
    if fail_in == "on_loop" and s.loops == at_iteration then error("loop broke") end
    return 1
  end
  s.on_stop = function() if fail_in == "on_stop" then error("stop broke") end end
  return s
end

local function run_capturing(script, opts)
  -- Through a Lua frame of this file, so the runner sees api_spec.lua as its caller.
  return pcall(function() bot.run(script, opts or { max_iters = 5 }) end)   -- not a tail call
end

T["runlog: a run opens with the manifest and pid, records state, and closes"] = function(assert_)
  local b = fake_bwu.with_runlog(fake_bwu.new())
  _G.bwu = b
  local ok = run_capturing(failing_script(nil))
  local rec = b._runlog
  assert_(ok, "a clean run does not raise")
  assert_(#rec.opens == 1, "one run opened")
  local o = rec.opens[1]
  assert_(o.name == "Crashy" and o.version == "1.2" and o.author == "spec", "manifest passed")
  assert_(o.pid == 4242, "the attached pid is passed (it gives the slot)")
  assert_(type(o.path) == "string" and o.path:find("api_spec.lua", 1, true), "the calling file is hashed")
  assert_(rec.crumbs[1] == "state STARTING->RUNNING" and rec.crumbs[2] == "state RUNNING->STOPPED",
          "state crumbs: " .. table.concat(rec.crumbs, " | "))
  assert_(#rec.crashes == 0, "no crash block")
  assert_(#rec.closes == 1 and rec.closes[1] == 8, "the run is closed")
end

T["runlog: an on_loop error is phase on_loop with its iteration and a raise-site traceback"] = function(assert_)
  local b = fake_bwu.with_runlog(fake_bwu.new())
  _G.bwu = b
  local ok, err = run_capturing(failing_script("on_loop", 3))
  local rec = b._runlog
  assert_(not ok and tostring(err):find("loop broke", 1, true), "the error is re-raised unchanged")
  assert_(#rec.crashes == 1, "one crash block")
  local c = rec.crashes[1]
  assert_(c.phase == "on_loop" and c.iteration == 3, "phase on_loop, iteration 3: " .. c.phase .. " " .. c.iteration)
  assert_(c.report:find("loop broke", 1, true) and c.report:find("stack traceback:", 1, true), "traceback text")
  assert_(c.report:find("api_spec.lua", 1, true), "the traceback reaches the failing script frame")
  assert_(rec.crumbs[#rec.crumbs] == "state RUNNING->ERROR", "the last crumb is the state change")
  assert_(#rec.closes == 1, "closed even after a crash")
end

T["runlog: an on_start error is phase on_start, not on_loop"] = function(assert_)
  local b = fake_bwu.with_runlog(fake_bwu.new())
  _G.bwu = b
  local ok = run_capturing(failing_script("on_start"))
  local c = b._runlog.crashes[1]
  assert_(not ok and c and c.phase == "on_start" and c.iteration == 0, "phase on_start, iteration 0")
end

T["runlog: an on_stop error is phase on_stop and is not re-raised"] = function(assert_)
  local b = fake_bwu.with_runlog(fake_bwu.new())
  _G.bwu = b
  local ok = run_capturing(failing_script("on_stop"))
  local c = b._runlog.crashes[1]
  assert_(ok, "on_stop failures stay swallowed, as before")
  assert_(c and c.phase == "on_stop" and c.report:find("stop broke", 1, true), "phase on_stop")
end

T["runlog: a second failure after the crash block becomes an ERROR line"] = function(assert_)
  local b = fake_bwu.with_runlog(fake_bwu.new())
  _G.bwu = b
  local s = failing_script("on_loop", 1)
  s.on_stop = function() error("stop also broke") end
  run_capturing(s)
  local rec = b._runlog
  assert_(#rec.crashes == 2 and rec.crashes[2].phase == "on_stop", "both offered to the sink")
  assert_(#rec.writes == 1 and rec.writes[1].level == 40 and rec.writes[1].msg:find("stop also broke", 1, true),
          "the refused second crash is kept as an ERROR line")
end

T["runlog: a surface without runlog_* runs exactly as before"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local ok, err = run_capturing(failing_script("on_loop", 2))
  assert_(not ok and tostring(err):find("loop broke", 1, true), "error still re-raised")
end

T["open interfaces carry type, client_opened and is_modal (wire v23)"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local rows, total = g:open_ifaces()
  assert_(#rows == 3 and total == 3, "three rows, total 3")
  assert_(rows[1].id == 1477 and rows[1].type == bot.Game.OPEN_IFACE_TYPE_OVERLAY
          and not rows[1].is_modal, "HUD panel is an overlay")
  assert_(rows[2].id == 517 and rows[2].type == bot.Game.OPEN_IFACE_TYPE_MODAL
          and rows[2].is_modal, "bank is modal")
  assert_(rows[3].type == bot.Game.OPEN_IFACE_TYPE_CHILD and rows[3].client_opened,
          "CS2-opened child carries the client_opened bit")
end

T["open-interface type constants mirror BWU_OPEN_IFACE_TYPE_*"] = function(assert_)
  local G = bot.Game
  assert_(G.OPEN_IFACE_TYPE_MODAL == 0 and G.OPEN_IFACE_TYPE_OVERLAY == 1
          and G.OPEN_IFACE_TYPE_CHILD == 3 and G.OPEN_IFACE_TYPE_UNKNOWN == 7, "0 / 1 / 3 / 7")
end

T["modal queries see only modal interfaces"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local modal = g:modal_ifaces()
  assert_(#modal == 1 and modal[1] == 517, "the bank is the only modal")
  assert_(g:is_modal_open(), "a modal is open")
  assert_(g:is_interface_open(1432) and not g:is_interface_open(1188), "is_interface_open by id")

  _G.bwu = fake_bwu.new({ open_ifaces_ = {
    { id = 1477, type = 1, client_opened = false, is_modal = false },
  } })
  g = bot.Game.attach()
  assert_(not g:is_modal_open() and #g:modal_ifaces() == 0, "overlays alone are not modal")
end

T["open-interface total reports truncation"] = function(assert_)
  _G.bwu = fake_bwu.new({ open_iface_total = 300 })
  local rows, total = bot.Game.attach():open_ifaces()
  assert_(#rows == 3 and total == 300, "the total comes through beside the rows")
end

-- ---- wire v24 ---------------------------------------------------------------

local NBSP = "\xC2\xA0"

T["v24: self carries run energy and weight"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local me = bot.Game.attach():self()
  assert_(me.run_energy == 73 and me.run_weight == 12, "run fields pass through")
end

T["v24: unknown run fields stay -1"] = function(assert_)
  _G.bwu = fake_bwu.new({ self_ = { valid = false, tile = { x = 0, y = 0, plane = 0 },
    server_index = -1, combat_level = 0, health = 0, max_health = 0, orientation = -1,
    run_energy = -1, run_weight = -1 } })
  local me = bot.Game.attach():self()
  assert_(me.run_energy == -1 and me.run_weight == -1, "out of world reads -1, not 0")
end

T["v24: npc rows carry active_type_id and combat_level"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local npcs = bot.Game.attach():npcs()
  assert_(npcs[1].type_id == 1234 and npcs[1].active_type_id == 1234, "no morph: active == base")
  assert_(npcs[2].type_id == 1234 and npcs[2].active_type_id == -1, "hidden morph stays -1")
  assert_(npcs[3].type_id == 9999 and npcs[3].active_type_id == 11476, "morph: active differs")
  assert_(npcs[3].combat_level == 41, "combat level passes through")
end

T["v24: player names pass through raw, NBSP kept"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local rows = bot.Game.attach():players()
  assert_(rows[2].name == "Sir" .. NBSP .. "Test", "raw name keeps U+00A0")
  assert_(rows[3].name == "", "undecoded name is empty")
  assert_(rows[2].name_truncated == false, "truncated flag passes through")
end

T["v24: names compare with NBSP normalised on both sides"] = function(assert_)
  local E = require("botwithus.entities")
  assert_(E.names_equal("Sir" .. NBSP .. "Test", "Sir Test"), "NBSP == space")
  assert_(E.names_equal("Sir Test", "Sir" .. NBSP .. "Test"), "either side")
  assert_(not E.names_equal("Sir Test", "SirTest"), "a space is not nothing")
  assert_(E.normalize_name("a" .. NBSP .. "b") == "a b", "normalize_name")
end

T["v24: an empty name never matches"] = function(assert_)
  local E = require("botwithus.entities")
  assert_(not E.names_equal("", ""), "empty never equals empty")
  assert_(not E.names_equal("", "Me") and not E.names_equal("Me", ""), "empty never matches")
  assert_(not E.names_equal(nil, "Me"), "a missing name never matches")
end

T["v24: players:named() filters by normalised name"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local hit = bot.players(g):named("Sir Test"):all()
  assert_(#hit == 1 and hit[1].server_index == 1001, "NBSP name found by its spaced form")
  assert_(bot.players(g):named(""):count() == 0, "empty filter matches nobody")
end

T["v24: player_appearance returns the agent's table"] = function(assert_)
  local reply = { render_id = 1426, npc_transform_id = -1, gender = 0,
                  slots = { { kit = 0, item = -1 }, { kit = -1, item = 841 } },
                  colours = { 3, 16 } }
  _G.bwu = fake_bwu.new({ appearances = { [1001] = reply } })
  local g = bot.Game.attach()
  local a = g:player_appearance(1001)
  assert_(a == reply, "the surface's table is returned")
  assert_(_G.bwu._state.appearance_calls[1] == 1001, "server index forwarded")
end

T["v24: player_appearance refusal is nil, code"] = function(assert_)
  _G.bwu = fake_bwu.new({ appearances = { [1002] = "appearance_not_loaded" } })
  local a, code = bot.Game.attach():player_appearance(1002)
  assert_(a == nil and code == "appearance_not_loaded", "refusal code: " .. tostring(code))
end

T["v24: player_appearance on an older host raises"] = function(assert_)
  _G.bwu = fake_bwu.new()
  _G.bwu.player_appearance = nil
  local ok, err = pcall(bot.Game.player_appearance, bot.Game.attach(), 1)
  assert_(not ok and tostring(err):find("needs wire v24", 1, true), "clear error: " .. tostring(err))
end

T["v25: self and player rows carry the server tile as a Tile, beside the visual tile"] = function(assert_)
  _G.bwu = fake_bwu.new()
  local g = bot.Game.attach()
  local me = g:self()
  assert_(me.tile.x == 3200 and me.server_tile.x == 3203, "server tile leads the visual tile")
  assert_(getmetatable(me.server_tile) == bot.Tile, "self server_tile is a Tile")
  local rows = g:players()
  assert_(rows[1].server_tile.x == 3203 and getmetatable(rows[1].server_tile) == bot.Tile, "player row")
  assert_(rows[3].server_tile.x == -1 and rows[3].server_tile.plane == -1, "unknown stays -1")
  assert_(g:npcs()[1].server_tile == nil, "npc rows do not carry it")
end

T["v25: an unknown server tile on self stays -1"] = function(assert_)
  _G.bwu = fake_bwu.new({ self_ = { valid = false, tile = { x = 0, y = 0, plane = 0 },
    server_index = -1, combat_level = 0, health = 0, max_health = 0, orientation = -1,
    run_energy = -1, run_weight = -1, server_tile = { x = -1, y = -1, plane = -1 } } })
  local st = bot.Game.attach():self().server_tile
  assert_(st.x == -1 and st.y == -1 and st.plane == -1, "out of world reads -1, not 0")
end

T["v25: overhead_text returns the reply, an empty table when silent, or nil, code"] = function(assert_)
  local reply = { text = "Cheep!", expires_in_ms = 1800, truncated = false }
  _G.bwu = fake_bwu.new({ overhead_texts = { ["npc:30"] = reply, ["npc:31"] = {},
                                             ["player:7"] = "channel_unsupported" } })
  local g = bot.Game.attach()
  assert_(g:overhead_text("npc", 30) == reply, "the surface's table is returned")
  local call = _G.bwu._state.entity_calls[1]
  assert_(call.kind == "npc" and call.index == 30, "kind and index forwarded")
  local silent = g:overhead_text("npc", 31)
  assert_(type(silent) == "table" and silent.text == nil, "silent is a table with no text")
  local none, code = g:overhead_text("player", 7)
  assert_(none == nil and code == "channel_unsupported", "beta channel: " .. tostring(code))
  local missing, why = g:overhead_text("npc", 99)
  assert_(missing == nil and why == "not_found", "refusal code: " .. tostring(why))
end

T["v25: headbars returns the list and its truncated flag, or nil, code"] = function(assert_)
  local bars = { truncated = true,
    { headbar_id = 0, value = 128, value_start = 200, start_cycle = 5000, duration = 30 } }
  _G.bwu = fake_bwu.new({ headbars = { ["npc:30"] = bars, ["npc:31"] = { truncated = false },
                                       ["player:7"] = "channel_unsupported" } })
  local g = bot.Game.attach()
  local got = g:headbars("npc", 30)
  assert_(got[1].value == 128 and got[1].value_start == 200 and got[1].value_end == nil, "row fields")
  assert_(got.truncated == true, "the agent's truncated passes through")
  assert_(#g:headbars("npc", 31) == 0, "no bars is an empty list")
  local none, code = g:headbars("player", 7)
  assert_(none == nil and code == "channel_unsupported", "beta channel: " .. tostring(code))
end

local function arrow_fixture()
  return { truncated = true,
    { source = "tree", slot = -1, type = 2, type_name = "tile_centre", target_type = "tile",
      target_index = -1, plane = 0, tile_x = 3201, tile_y = 3200, range_tiles = 12 },
    { source = "slot", slot = 3, type = 1, type_name = "npc", target_type = "npc",
      target_index = 55, plane = 0, tile_x = -1, tile_y = -1, range_tiles = 5 } }
end

-- The agent reads the stored coordinate for every arrow type, so an entity arrow can carry one.
local function entity_arrow_with_coordinate(kind, type_id)
  return { source = "slot", slot = 1, type = type_id, type_name = kind, target_type = kind,
           target_index = 55, plane = 0, tile_x = 3201, tile_y = 3200, range_tiles = 5 }
end

T["v25: an entity arrow with a coordinate gets no Tile, and queries do not rank it"] = function(assert_)
  for kind, type_id in pairs({ npc = 1, player = 10 }) do
    _G.bwu = fake_bwu.new({ hint_arrows = { truncated = false, entity_arrow_with_coordinate(kind, type_id) } })
    local g = bot.Game.attach()
    local row = g:hint_arrows()[1]
    assert_(row.tile == nil and row.tile_x == 3201, kind .. ": raw coordinate kept, no Tile")
    local here = bot.Tile.new(3200, 3200, 0)
    assert_(bot.hint_arrows(g):within(here, 50):count() == 0, kind .. ": not within")
    assert_(bot.hint_arrows(g):nearest(here) == nil, kind .. ": not nearest")
  end
end

T["v25: hint_arrows keeps the agent's truncated flag, either way"] = function(assert_)
  for _, flag in ipairs({ true, false }) do
    _G.bwu = fake_bwu.new({ hint_arrows = { truncated = flag } })
    assert_(bot.Game.attach():hint_arrows().truncated == flag, "truncated " .. tostring(flag))
  end
end

T["v25: hint_arrows adds a Tile for tile arrows only, and keeps the truncated flag"] = function(assert_)
  _G.bwu = fake_bwu.new({ hint_arrows = arrow_fixture() })
  local rows = bot.Game.attach():hint_arrows()
  assert_(#rows == 2 and rows.truncated == true, "two rows and the flag")
  assert_(getmetatable(rows[1].tile) == bot.Tile and rows[1].tile.x == 3201, "a tile arrow has a Tile")
  assert_(rows[2].tile == nil and rows[2].target_index == 55, "an npc arrow has its index, no Tile")
  _G.bwu = fake_bwu.new({ hint_arrows = { truncated = false,
    { source = "tree", slot = -1, type = 2, type_name = "tile_centre", target_type = "tile",
      target_index = -1, plane = -1, tile_x = 3201, tile_y = 3200, range_tiles = 12 } } })
  assert_(bot.Game.attach():hint_arrows()[1].tile == nil, "a plane outside 0..3 has no Tile")
  assert_(rows[1].type_id == 2, "type_id aliases type")
end

T["v25: hint_arrows refusal is nil, code"] = function(assert_)
  _G.bwu = fake_bwu.new({ hint_arrows = "channel_unsupported" })
  local rows, code = bot.Game.attach():hint_arrows()
  assert_(rows == nil and code == "channel_unsupported", "beta channel: " .. tostring(code))
end

T["v25: the hint_arrows query filters, and skips arrows with no tile"] = function(assert_)
  _G.bwu = fake_bwu.new({ hint_arrows = arrow_fixture() })
  local g = bot.Game.attach()
  assert_(bot.hint_arrows(g):count() == 2, "both arrows")
  assert_(bot.hint_arrows(g):of_type(1):first().target_index == 55, ":of_type matches the arrow type")
  local here = bot.Tile.new(3200, 3200, 0)
  assert_(bot.hint_arrows(g):within(here, 50):count() == 1, ":within skips the arrow with no tile")
  assert_(bot.hint_arrows(g):nearest(here).type == 2, ":nearest skips the arrow with no tile")
end

T["v25: a refused hint_arrows query reads as no arrows"] = function(assert_)
  _G.bwu = fake_bwu.new({ hint_arrows = "not_in_world" })
  assert_(bot.hint_arrows(bot.Game.attach()):count() == 0, "empty, no crash")
end

T["v25: entity reads on an older host raise"] = function(assert_)
  for _, name in ipairs({ "overhead_text", "headbars", "hint_arrows" }) do
    _G.bwu = fake_bwu.new()
    local g = bot.Game.attach()
    _G.bwu[name] = nil
    local ok, err = pcall(g[name], g, "npc", 1)
    assert_(not ok and tostring(err):find("needs wire v25", 1, true), name .. ": " .. tostring(err))
  end
end

return T
