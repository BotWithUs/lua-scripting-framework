# lua-scripting-framework

The **Lua scripting API** for BotWithUs — an ergonomic, author-facing library for writing
game scripts in Lua. It is open source (MIT) and targets **Lua 5.4** (the version the native
host embeds); LuaJIT and Lua 5.1-5.3 are not supported.

Scripts run inside the native hybrid host (`native-scripting-host`), which embeds a Lua
interpreter and installs one global, `bwu` — a flat surface onto the game (snapshot reads,
actions, pathing). This framework is a thin, idiomatic layer over that surface, so scripts
read like game logic rather than wire calls. The same surface backs the Python API
(`python-scripting-framework`); both languages are frontends on one native runtime.

```lua
local bot = require("botwithus")

local TREE = 1276   -- loc TREE: trees are scenery objects, not NPCs

local script = { manifest = { name = "Woodcutter", author = "you", version = "1.0" } }

function script.on_start(ctx)
  print("at " .. tostring(ctx.game:self().tile))
end

-- return a delay in SERVER TICKS, or a negative number to stop
function script.on_loop(ctx)
  local me   = ctx.game:self()
  local tree = bot.objects(ctx.game):of_type(TREE):nearest(me.tile)
  if not tree then return -1 end
  -- object option 1 ("Chop down"): p1 = loc id, p2 / p3 = its tile. Like a click, it makes
  -- the client walk the player to the tree first.
  ctx.game:do_action({ id = 3, p1 = tree.id, p2 = tree.tile.x, p3 = tree.tile.y })
  return 5
end

-- Run directly (the host calls the file with no arguments), it runs itself; a loader that
-- calls the file with an argument, as `require` does, just gets the table.
if select("#", ...) == 0 then bot.run(script) end
return script
```

Run it: `bwu_host --lua examples/woodcutter.lua` (see `native-scripting-host`). A script file
**returns its script table**, so a script loader can list it without running it. The GUI is
such a loader (see *Running under the GUI* below).

## The lifecycle

`on_config_update(ctx, config)` with the initial settings → `on_start(ctx)` once →
`on_loop(ctx)` repeatedly → `on_stop(ctx)` once. `on_loop` returns a **delay in server
ticks**; a negative return stops the script. Only `on_loop` is required.

The unit is not the same in every host. Lua counts **server ticks** (600 ms each). The Java
host (`BotScript.onLoop()`) and the Python frontend (`on_loop`) return **milliseconds**. In
all three a negative value stops the script. So `return 5` waits five ticks (about 3 s) in Lua
but 5 ms in Java or Python. When you port a script, convert the delay; do not copy it over.

**Stopping.** When the GUI stops a run, `ctx:stopping()` turns `true`, `ctx:sleep_ticks(n)`
returns `false` at once (it returns `true` when the ticks passed), no further `on_loop` runs,
and `on_stop` runs. A script stuck in its own busy loop does not see the stop; after 10 s the
GUI ends the process. So wait with `ctx:sleep_ticks`, and check `ctx:stopping()` inside any
long loop of your own. A blocking walk (`ctx.game:walk(...)`) also ends early on stop, with
its normal "cancelled" result, and `clients` waits (`:wait_for`, `:wait_attached`) return
`nil, "stopping"`. On the command line no stop request reaches a run: `ctx:stopping()` is
always false, and a run ends when `on_loop` ends it, it fails, or its client exits.

**The client exiting.** When the game client goes away, the run ends on its own, in the GUI
and through `bot.run` alike: no further `on_loop` runs, then `on_stop` runs, and then the game
is detached. In `on_stop` the game is still attached and its reads return the last frame,
so it can log where the character was; actions no longer reach the client. The client counts
as gone when the host no longer lists it **and** its snapshot cannot be read, or its server
tick has stood still for 6 s and a second look 1 s later still does not find it. One missed
look never ends a run, and a stalled tick while the client is listed (the lobby, a frozen
client) is not an exit. A `ctx:sleep_ticks(n)` running when the client goes returns `false`
(within about 7 s at most). A Game passed in as `bot.run`'s `opts.game` is released too
when its client exits, after `on_stop`.

On a plain stall `ctx:sleep_ticks(n)` keeps waiting for the ticks. This differs on purpose
from the Python framework, whose `sleep_ticks` returns `False` after 6 s: a Lua delay is in
ticks, and a fixed timeout would cut short any sleep longer than 10 ticks.

**Changes for existing scripts on the command line.** Four things differ from earlier
releases when a script runs through `bot.run`:

- the manifest is checked before the run starts: `name`, `version`, `author`,
  `description` and `category` must be strings when set (a numeric `version = 1.0` is now
  refused), in bytes `name` 1..128, `version` 1..64, `author` 0..128, `description`
  0..4096 and `category` 1..64;
- `on_config_update(ctx, config)`, when defined, is called with the defaults before
  `on_start`; if it raises, neither `on_start` nor `on_stop` runs;
- `ctx:sleep_ticks(n)` returns a boolean (`true` when the ticks passed) instead of nothing;
- the run ends when its client exits (see above) instead of waiting for a tick forever.

## Settings (config fields)

A script declares its settings as `config_fields`, and the GUI shows them as a form:

```lua
local config = require("botwithus.config")

script.config_fields = {
  config.int_field("logs", "Logs per trip", 28, { min = 1, max = 28 }),
  config.choice_field("tree", "Tree", { "Tree", "Oak", "Willow" }, "Oak"),
  config.bool_field("bank", "Bank the logs", true),
  config.string_field("note", "Note", "", { max_len = 64 }),
  config.item_id_field("food", "Food"),   -- default -1: no item
}

function script.on_config_update(ctx, cfg)
  -- cfg holds every field: { logs = 28, tree = "Oak", bank = true, note = "", food = -1 }
end
```

`config_fields` may also be a function `config_fields(script)` returning the list; the
helpers just build plain tables with the keys `key`, `kind`, `label`, `default`,
`description`, and per kind `min` / `max` / `step`, `max_len` or `options`.
`on_config_update(ctx, config)` is called with the full set once before `on_start`, and again
between iterations whenever the user changes a setting; `ctx.config` always holds the set in
force (a new table each time). A change ends the sleep after `on_loop` early, so it applies
even while the server tick is stalled (in the lobby, or a frozen client); a `ctx:sleep_ticks`
the script calls itself still waits the full ticks. On the command line the script gets the
defaults.

The rules are stricter than the Java host's in four places, and a script that breaks one is
refused before it runs: a `choice` default must be one of its options, a `choice` needs at
least one option, an `item_id` default must be `-1` or more, and a `string` default over 256
bytes needs a larger `max_len`. An invalid saved value is replaced by the field's default.

The manifest is `{ name, version, author, description, category }`. `name` defaults to the
file name, `version` to `"1.0"`, `author` and `description` to `""`. `category` is optional;
use one of the Java host's category names (`Skilling`, `Combat`, `Woodcutting`, ...) to group
the script in the GUI.

## Running under the GUI

`bwu_host` with no arguments opens the GUI. It lists the `.lua` files in
`~/.botwithus/scripts/lua` and runs each one in its own worker process against the client you
pick. To list a script it **loads the file** as `chunk(modname, path)`, so:

- a **plugin** returns its script table, and the GUI shows its manifest and settings and
  drives its lifecycle itself;
- a file that returns anything else is **self-running**: the GUI lists it by its file name
  with no settings, and runs it like the command line does, with zero arguments. Its
  `Game.attach()` / `bot.run` attach to the client the GUI picked. Inside a GUI run, `bot.run`
  ignores `max_iters` (with one info line in the log) and runs until `on_loop` ends it, the
  client exits or the GUI stops it. A self-running script that loops on its own should
  check `bot.stopping()` (true once the GUI stops the run) and finish up.

The script's own folder is put first on `package.path`, so a script can `require` the
files beside it (`require("helpers")` finds `helpers.lua` or `helpers/init.lua` next to it).
Lua separates `package.path` entries with `;`, so this does not work from a folder whose
name contains `;`.

Loading a file to list it runs its top level, so keep the self-run under
`if select("#", ...) == 0 then ... end`, as every example does. Attaching to a client while the
file is being listed fails with `attach during load: guard the self-run`. `print`, `io.write`
and `bwu.log` output shows in the GUI's log view as well as in the run log.

The entry points the host calls are in `botwithus.worker` (`describe(path)`,
`run(path, client_pid)`); scripts do not call them.

## Logging and run logs

Use `bwu.log` rather than `print`:

```lua
bwu.log.debug("checking bank at", tile)
bwu.log.warn("no food left")
```

`bwu.log.debug/info/warn/error` take any values (joined with spaces, like `print` with
tabs). Under `bwu_host` every run of a script writes one file under
`~/.botwithus/logs/scripts/<script-slug>/`, redacted before it reaches disk (account and
character names, emails, tokens, IPs, your user folder). It holds DEBUG and up: `bwu.log`,
`print`, `io.write` and `io.stderr:write`; the console shows INFO and up. When `bot.run`
stops on an error, the file ends with a crash block: the phase (`on_start`, `on_loop` with its
iteration, `on_stop`), the traceback taken where the error was raised, the innermost frame in
your code, and the last 200 host calls the script made. The native host owns the file and the
redaction; `bot.run` only tells it the phase. `io.stdout` / `io.stderr` are proxies under the
host, so `io.type(io.stderr)` is `nil` there. The host also loads every Lua file under a short
chunk name, so tracebacks read `myscript.lua:12` and `botwithus/script.lua:138` rather than a
full install path (which could carry your Windows user name). A script that finds its own
folder from `debug.getinfo(1, "S").source` only gets one when it was launched by a relative path.

## The one pacing rule

There are three clocks on the surface, and only one is for pacing: **`server_tick`**
(~0.6s). `ctx:sleep_ticks(n)` waits for `server_tick` to advance by `n` and nothing else.
`game_cycle` (~20ms) and `publish_seq` are exposed but are *not* timing clocks — they live
in different number spaces, and pacing off them once shipped a ~30× speed bug. The API
gives you `sleep_ticks`, not a millisecond timer, on purpose.

## Modules

| Module | What it gives you |
|---|---|
| `botwithus` | umbrella: `run`, `stopping`, `npcs`, `players`, `objects`, `ground_items`, `Game`, `Tile`, `Actions`, `Events`, `Input`, `clients`, `Variables`, `Inventory`, `Skills`, `Components`, `ui(game)`, `GameUi` |
| `botwithus.game` | `Game.attach()`, `:self()`, `:npcs()`, `:players()`, `:objects()` (visible scenery with `shape` / `rotation` / `resolved_id`), `:open_ifaces()` (each open interface's `type` / `client_opened` / `is_modal`, plus the table total) / `:is_interface_open()` / `:modal_ifaces()` / `:is_modal_open()`, `:clocks()`, `:walk_to()` (one hop), `:path()` (query), `:walk()` (full pathed walk that executes transitions), `:walk_cancel()`, `:queue_actions()` / `:try_queue_actions()` (one round trip, all or nothing), `:poll_events()`, `:schedule_break(seconds)` / `:interrupt_break()`, `:varc_int()` / `:varc_string()`, `:read_varp(s)` / `:read_varbit(s)` / `:varp_state()` / `:varp()` / `:varp_long()` / `:varbit()`, `:overhead_text(kind, index)` / `:headbars(kind, index)` / `:hint_arrows()` (each nil, code on refusal). Player and self rows carry `server_tile` beside the visual `tile`. Host ABI 5 adds `:backpack()` / `:equipment()` / `:bank()` / `:inventory(id)` / `:inventories()`, `:skills()` / `:skill(id or name)`, `:ground_items()`, `:projectiles()`, `:game_state()` / `:is_logged_in()` (from the snapshot), `:login_state()` / `:current_world()` / `:account_info()` (one round trip each), the component reads `:component()` / `:components()` / `:component_ops()` / `:static_children()` / `:dynamic_children()` / `:interface_tree()` / `:component_at()`, and the escape hatches `:rpc_raw(method, params)` and `:snapshot_bytes()`. Self rows gain `is_member`, `target_index` / `target_type`, `moving`, `stance_id`, `spot_anim_id`, `following_index`; NPC rows gain `animation_id`, `hp` / `max_hp` and the last four; player rows the last four. On an older host these raise naming the ABI they need |
| `botwithus.config` | settings fields: `int_field`, `string_field`, `bool_field`, `choice_field`, `item_id_field`, plus `validate_fields`, `validate_manifest`, `defaults` |
| `botwithus.worker` | the GUI's entry points (`describe`, `run`); called by the host, not by scripts |
| `botwithus.variables` | the varp state names (`SET`, `DEFAULT`, `NO_SUCH_VARP`, `UNAVAILABLE`) |
| `botwithus.entities` | fluent queries: `:of_type()`, `:within()`, `:where()`, `:nearest()`, `:all()`; on objects too `:animating()` / `:with_animation(...)` (loc rows carry `animation_id` from host ABI 8) |
| `botwithus.clients` | client management: `clients.new()` -> `:accounts()`, `:launch()` (-> `:wait_attached()`), `:stop()`, `:clients()`, `:attach()` (once per process), events via `:poll()` / `:pump()` / `:wait_for()` / `:on()`, `:on_close_requested()` and `:ack_close()`. See [docs/CLIENTS.md](docs/CLIENTS.md) |
| `botwithus.tile` | `Tile` with Chebyshev (8-directional) distance |
| `botwithus.actions` | action ids + builders: `walk_to(x, y)`, `component_click(iface, comp [, option = 1 [, sub_slot = -1]])`, `dialogue_option(iface, comp)`, `component_drag(source, target)` |
| `botwithus.events` | agent event decoding for `Game:poll_events()`: `varp_change` / `varbit_change` / `varc_change` (`id`, `old_value`, `new_value`), `obj_var_change` (`inv_id`, `slot`, `var_id`, ...), `chat_message` (`msg_type`, `sender`, `text`), `hitmark`, `headbar`, `spot_anim` (`target_index`, `target_type`: `TARGET_PLAYER` / `TARGET_NPC`), `action_refused` (`reason_name` `no_target` / `anchor_timeout` / `no_opener`, `anchor_name`, `held_ms`), `action_executed` and `key_input` (`key`, `is_alt` / `is_ctrl` / `is_shift`, `synthetic`, `text_input_focused`, `is_repeat`); other types pass through as raw `{ type, body }` |
| `botwithus.inventory` | an inventory view (`game:backpack()` ...): `:count(m)` (stacks summed), `:contains(m)`, `:find(m)` / `:find_all(m)`, `:items()`, `:slots()`, `:slot(n)` (0-based), `:free_slots()`, `:is_empty()` / `:is_full()`, `:is_present()`. A matcher `m` is an item id, a list of ids, a predicate, or (host ABI 7) an item name: a case-insensitive substring, names from the cache, a note reading as its item. `:count_named(name, names)` / `:find_named` / `:find_all_named` / `:contains_named` take your own `names` function. A closed bank is absent, not empty |
| `botwithus.definitions` | host ABI 7: cache definitions. `item(id)` / `npc(id)` / `loc(id)` (names, ops, stackable, noted, members, category, ...), `params(type, id)`, `int_param`, `json(type, id)` for the long tail (enum, struct, param, varbit, inv, quest, world map element), `item_name(id)`, `available()`. A missing id is nil; no cache raises with the host's reason |
| `botwithus.worldmap` | host ABI 7: world map elements. `elements(area_id, { name, category, near, radius, plane })` (area 28, the main world, by default; `area_id` kept), `nearest(x, y, filter)`, `MAIN_AREA_ID` / `ALL_AREAS` |
| `botwithus.skills` | skill ids by name (`Skills.WOODCUTTING`), `Skills.name(id)`, `Skills.id(name)` |
| `botwithus.components` | the interface component reads over the agent's RPCs, and `pack` / `unpack` of `(iface << 16) \| comp`. For dynamic children with their sub ids use `game:dynamic_children_with_sub` (host ABI 6) |
| `botwithus.component_node` | typed components: `game:component_node(iface, comp)` (nil when it does not exist), `:component_nodes(targets)` (at most 64, in order; a missing one has `:exists()` false), `:component_tree(iface[, comp])` (`:root()`, `:node(iface, comp)`, `nodes`, `count`) and `:component_node_at(x, y)` (raw **screen** pixels). A node is the wire table (`node.text`, `node.item_id`, ...) plus methods: `:kind()` (a `bot.ComponentCategory`), `:is_hidden()` / `:is_visible()` (its own flag), `:is_visible_global()` (on screen), `:parent_node()`, `:children()`, `:descendants()`, `:ops()`, `:options()`, `:has_option(name)`, `:interact(name)`, `:interact_op(op)`, `:select_dialog_option()`, `:drag_onto(target)`. Mind the colon: `node.is_hidden` is a function, and `node.hidden` is 0 or 1, both true in Lua |
| `botwithus.grand_exchange` | host ABI 6: `game:ge_offers()` rows with `in_use` / `is_sell`, `GrandExchange.in_use(offers)`, the stage and type constants |
| `botwithus.worlds` | host ABI 6: `game:world_list()` rows with `members` / `skill_total` / `classic_only` / `eoc_only`, `is_fetched`, `Worlds.find(list, id)`; `game:set_world(id)` / `game:hop_world(id[, timeout_ms])` |
| `botwithus.target` | host ABI 6: use-on. `game:target_mode()`, `game:use_on_component` / `:use_on_npc` / `:use_on_object` and the backpack forms `:use_item_on_item` / `:use_item_on_npc` / `:use_item_on_object`; `Target.ref`, `Target.backpack(slot)`. Also on Game: `:world_to_screen(tiles)`, `:static_children_with_sub` / `:dynamic_children_with_sub`, `:script_handle` / `:execute_script` / `:destroy_script_handle` |
| `botwithus.game_ui` | the game's own UI components, shaped like Jagex's `ui.*` plugin API: `game:ui()` / `ctx.ui` -> `ui.Canvas.new(parent)`, `ui.Interfaces:GetComponent(iface, comp)`, `comp:SetPos(x, y)`, `canvas:AddLine(...)`, `comp:Destroy()`, `comp:Subscribe(ui.Hook.DESTROYED, fn)`. See [docs/UI.md](docs/UI.md) |
| `botwithus.input` | the game's input dialog: `Input.dialog(game)` with `:mode()`, `:is_open()`, `:text()`, `:enter_amount(3 \| "10k")` / `:enter_text(name)` (type and submit), `:submit()`, `:cancel()`, `:backspace(n)`, `:clear()` (false when the dialog is closed or in the wrong mode; text it would reject raises before anything is sent). Low level: `KeyStroke` with `ENTER` / `BACKSPACE` / `ESCAPE`, `fire_keys`, `type_text`, `component_trigger` |
| `botwithus.timing` | condition waits bound to a Game (`Timing.for_game(game)`: `:until_`, `:while_`, `:until_ticks`, `:ticks`, `:delay_ticks`; also on ctx as `ctx:delay_until(cond, ms)` / `:delay_while` / `:delay_until_ticks(cond, n)` / `:delay_ticks(min, max)`). Each returns whether its condition was met, ends within a poll of a stop or the client exiting, and holds while the run is paused (`ctx:pause()` / `:resume()`) |
| `botwithus.timers` | `Stopwatch`, `Timer` (random min..max countdown, `reset` re-rolls) and `Durations` (`format`, `per_hour`). The default clock is the host's millisecond monotonic clock `bwu.monotonic_ms` (host ABI 8); on an older host it is `os.time()`, one-second resolution |
| `botwithus.gameval` | gameval names, by the Java host's `GamevalType` strings: `id(type, name)`, `name(type, id)`, `component(name)`, `starting_with(type, prefix, limit)`, `available()`, `ref(type, name, fallback):id()` (host ABI 8). The modules below address their interfaces, components and variables by these names, falling back to the ids they were written with (one warning per name) when a name does not resolve |
| `botwithus.area` | `Area.rect` / `rect_of` / `around` / `circle` / `polygon`: `:contains(tile or row or x, y, plane)`, `:random_tile()`, `:random_reachable_tile(game)`. `Tile` gains `euclidean`, `region_id` / `region_x` / `region_y`, `offset`, `with_plane` (`bot.Coordinate` is `Tile`) |
| `botwithus.match` | item matchers for inventory views: `exact(...)` (whole names), `pattern(...)` (whole-name Lua patterns), `category(n)`, `option(name)`, `ids(...)`, `negate(m)`. Views also gain `find_exact`, `contains_all_of` / `_any_of` / `_any_except`, `items_with_option`, `interact(target, option)` (the live menu's op) and `use(target)` |
| `botwithus.bank` | `Bank.new(game)`: `open()` (booth or chest, else a banker), `deposit` / `withdraw(target, Bank.ONE..ALL)`, `deposit_all(target)` / `deposit_all_except(target)` (one Deposit-All per item), presets, `load_last_preset()`, `set_withdraw_mode(Bank.NOTE)` (clicked only when it differs). A target is an id, an EXACT name, a list, or a matcher |
| `botwithus.xp` | `display_name`, `table_for(skill)`, `STANDARD` / `ELITE` (`xp_for_level`, `level_for_xp(xp[, cap])`, `xp_to_next_level`), `virtual_level(row)`, `tracker(game, skill)` (`xp_gained`, `xp_per_hour`, `time_to_next_level_ms`) |
| `botwithus.interact` | names and menu options of NPC / object / ground-item rows from the cache, and clicks by option name. Entity queries gain `with_option`, `named_any_of`, `name_matching`, `with_ids`, `animating`, `with_stance`, `moving`, `with_combat_level`, `with_health(_percent)`, `inside` / `outside`, `reachable`, `within_distance`, `last`, `random`, `nearest_to`, `interact(row, option)` |
| `botwithus.actionbar` | the active bar's slots (ability, item, empty), `use_slot` / `use_ability`, `cooldown(ability)` through client scripts 8247 then 6506 (UNKNOWN when they fail; client cycles), `global_cooldown()` |
| `botwithus.prayers` | points (tenths), book, `is_active` / `active_prayers`, `info` (the tier for the level), `toggle` (window open), `open_window`, quick prayers |
| `botwithus.combat` | life / prayer / summoning points, adrenaline, own name, `target()`, `is_in_combat(history)`; `Combat.history(game)` keeps recent hitmarks fed from `poll_events()` |
| `botwithus.changes` | `Changes.new(game):poll()`: inventory_change and skill_change events derived once per server tick |
| `botwithus.summoning` / `lodestones` | the familiar from its pouch params, beast of burden (inventory 530), the familiar buttons; lodestone unlocks and `teleport` / `teleport_to_previous` (stop-aware waits, one open retry, the settle wait) |
| `botwithus.component_query` | `CQ.new(game, iface[, comp])` with `with_option`, `has_default_option`, `with_item_name` / `_category` / `_amount`, `with_kind`, `with_gameval(...)`, text and sprite filters; terminals return typed nodes, plus `:tree()`, `:root()` and `:interact_first(option)`; `node:interact(option)` (or `CQ.interact(game, node, option)`) sends the node's own sub. `CQ.LAYER` .. `CQ.CUTSCENE` are the categories |
| `botwithus.dialog` | `get_text` / `get_title` (NPC 1184, player 1191, message 1186, item 1189), `continue_dialog`, multi-choice `options` / `select`, `plain`, and `Dialog.Confirm` (destroy prompt) |
| `botwithus.quests` | `status(id, gameval name or display name)` (`not_started` / `started` at or above the start value / `complete` / `unknown`), stubs read as their listed quest, `unmet_requirements` |
| `botwithus.deposit_box` / `loot` / `buffs` / `hud` | the deposit box and the area-loot window (buttons by their live option), buffs from their varbits, HUD tabs through RIBBON_WINDOWS and the button's own Open / Close; `game:logout()` / `game:exit_to_lobby()` |

## Managing clients

A **management script** launches and stops game clients through the BotWithUs launcher's
background service, and can answer when the launcher asks to close for a data update:

```lua
local cm     = bot.clients.new()
local launch = assert(cm:launch(cm:accounts()[1].id))
local game   = assert(launch:wait_attached(300))   -- attaches once the client is injected
cm:stop(launch.client_id, "graceful")
```

Lua scripts have one thread, so events are read with `cm:poll()` / `cm:pump()` /
`cm:wait_for()`, and handlers run only inside those calls. With no close handler, nothing is
answered and the script keeps running. See [docs/CLIENTS.md](docs/CLIENTS.md) and
`examples/manager.lua`.

## Plugin UI: the game's own components

`ctx.ui` (or `game:ui()`) creates native game components, the ones Jagex's Lua plugin API
makes, in the shape of that API, so its snippets port almost verbatim:

```lua
local area = ctx.ui.Interfaces:GetComponent(1477, 61)   -- TOPLEVEL_V2__GAME_AREA
local c = ctx.ui.Canvas.new(area)
c:SetSize(300, 300)
c:AddOutline(0, 0, 200, 200, 5, 0xFF0000FF)
```

Calls raise on failure, with the agent's own message. Everything a run made is destroyed when
the run ends. See [docs/UI.md](docs/UI.md) for what is supported, the errors and the events.

## Queueing actions: all or nothing

`ctx.game:queue_actions(list)` sends up to `bwu.MAX_ACTION_BATCH` actions in one round trip.
The agent queues **every** action or **none**: it refuses the whole batch (`batch_too_large`,
`queue_full`, `action_id_required`, `bad_param`) rather than queueing part of it. On success
it returns `#list`; otherwise it raises, and the error says plainly whether anything was
queued. `:try_queue_actions(list)` does not raise:

```lua
local n, msg, outcome = ctx.game:try_queue_actions(list)
if n then ...                                   -- all #list queued
elseif outcome == bot.Game.QUEUED_NONE then ... -- refused: nothing queued, safe to retry
else ... end                                    -- QUEUED_UNKNOWN (timeout, pipe gone): check first
```

The host tells the two failures apart (`"refused"` or `"unknown"`). On a `bwu_host` too old to
say, a failure counts as `QUEUED_NONE` only when the message names one of the agent's refusal
codes, and as `QUEUED_UNKNOWN` otherwise. An agent from before all-or-nothing could queue a
prefix; that comes back as `QUEUED_PREFIX` with the count as a fourth value.

`ctx.game:do_action(a)` queues one action and returns `true`, or `false` and the host's error
(for example `queue_action: queue_full`).

An action the agent queued can still be dropped later if its target never becomes
clickable. `ctx.game:poll_events()` then carries an `action_refused` event with the action
as queued, `reason_name` and how long it was held; no `action_executed` follows it.

## Breaks

`ctx.game:schedule_break(seconds)` holds the action queue for that many **seconds**
(fractions allowed): `schedule_break(300)` is a five-minute break. The agent counts in
milliseconds, so the value is rounded to the nearest millisecond; under 1 ms or over
`Game.MAX_BREAK_SECONDS` (about 24.8 days) raises without sending. `interrupt_break()` ends
a break early. `has_breaks()` is false on a `bwu_host` that predates them, and both calls
then raise.

## Walking: two styles

- `ctx.game:walk_to(x, y)` — queue **one** WALK hop. You write the per-tick loop (plan with
  `:path()`, step, repeat). Non-blocking; paces with `ctx:sleep_ticks`.
- `ctx.game:walk(x, y, plane, radius)` — a **full pathed walk** through the native executor:
  it plans, walks, re-plans, and **executes transitions** (doors, stairs, teleports, dialogue)
  until it arrives. **Blocks** for the whole route and returns `(arrived, err)`;
  `:walk_cancel()` stops it. See `examples/banker.lua`.
- `ctx.game:walk_ex(...)` — the same blocking walk, returning a result table: `status`,
  `fail_step` / `fail_transition`, `transition` (the loc, NPC or chain the walker last tried,
  as the host saw it), `replans`, `elapsed_ms`, `error` and `events`.
- `ctx.game:walk_start(...)` + `:walk_events(since)` / `:walk_wait(ms)` / `:walk_status()` —
  the non-blocking form. Lua has no threads, so this is how a script watches a walk and steps
  in (on `STUCK`, say) instead of waiting for the walker to spend its re-plans:

```lua
local W = require("botwithus.walk")
if g:has_walk_progress() then            -- false on a bwu_host that predates it
  assert(g:walk_start(3165, 3486, 0, 2))
  local seen, r = 0, nil
  repeat
    local evs = g:walk_events(seen); seen = seen + #evs
    if W.has_event(evs, W.EV_STUCK) then g:walk_cancel() end
    r = g:walk_wait(600)
  until not W.is_running(r)
  local t = W.failed_on_transition(r)
  if t then print("failed on", t.kind, t.object_id, t.x, t.y, t.interact_attempts) end
end
```

**Walk options.** `:path`, `:walk`, `:walk_ex` and `:walk_start` take an optional trailing table:
`{ exclude = { ... }, exclude_loc_siblings = true, disabled_moves = W.moves_mask(W.MOVE_CHARTERS) }`.

- `exclude` lists transition indices the planner must not use, on every plan and re-plan.
  Take them from `r.fail_transition` or `transition.transition_index`, and only when the value
  is 0 or more: it is -1 when no transition failed (a walk step did, or there was no route), and
  the host raises on a negative index.

This is how a script routes around a transition that failed:

```lua
local r = assert(g:walk_ex(x, y, p, 2))
if r.fail_transition >= 0 then
  r = g:walk_ex(x, y, p, 2, { exclude = { r.fail_transition }, exclude_loc_siblings = true })
end
```

Options are never silently ignored:

- A table with every field at its default is the old call.
- Anything else on a bwu_host without options (`g:has_walk_options()` false) raises.
- An exclusion on a worldwalker.dll that cannot honour it raises "cannot exclude
  transitions". `g:walk_options_supported()` tells you in advance.

**Avoid areas and route links (host ABI 7).** `avoid = { ... }` in the same table
lists tile rectangles the walker never routes through (`W.area(min_x, min_y, max_x, max_y[,
plane])`, `W.box(x1, y1, x2, y2[, plane])`, `W.around(x, y, r[, plane])`; no plane means every
plane; at most 64). No walk step lands on one, no door, boat or teleport is taken that starts or
lands in one, and the walk clicks round them a step at a time when near. An area holding the start
or the goal is lifted for that plan. A route that can only cross one fails with no route.
`g:path_route(x, y, plane, opts)` plans once and returns `{ steps, links }`: the transports and
teleports in order, each with `kind`, `origin`, `object_id`, `from`, `to`, fairy-ring `code` and
teleport `name` (`W.teleports(route)` picks the global teleports).

```lua
local guards = W.around(3222, 3218, 4, 0)
local r = g:walk_ex(3165, 3486, 0, 2, { avoid = { guards } })
local route = g:path_route(3165, 3486, 0, { avoid = { guards } })
for _, link in ipairs(route.links) do print(link.kind, link.name, link.to.x, link.to.y) end
```

Areas are refused, never ignored: on a bwu_host older than ABI 7 (`g:has_avoid()` false) here, and
on an older worldwalker.dll without avoid areas with the host's "cannot avoid areas". An empty
`avoid` is the old call.

## Cache definitions and the world map (host ABI 7)

```lua
local Defs, WorldMap = require("botwithus.definitions"), require("botwithus.worldmap")
local whip = Defs.item(4151)                     -- whip.name, whip.inventory_ops[2] == "Wield"
print(Defs.item_name(1512))                      -- "Logs": a note reads as its item
local lodestone = WorldMap.nearest(3233, 3222, { category = 2613, radius = 10 })
```

Every world map element belongs to an area, and its tile is in that area's map space. Area 28,
the default, draws a few regions (Prifddinas, Ashdale) away from their real tiles and places them
again, at the real tile, in their own area: the Prifddinas lodestone is (4576, 2665) in area 28 and
(2208, 3361) in area 231. Many definitions have no name (the lodestones among them): match by
`category` and tile.

## Varps and varbits: decide on the state, not the value

Varps are set lazily by the server, so most have no client-side entry at all, and a value
alone can't tell you whether one is set: a set varp can hold `-1`, and so can a varp at its
default. Every read carries a `state` string:

```lua
local V = require("botwithus.variables")
local r = ctx.game:read_varp(3)          -- or :read_varps / :read_varbit / :read_varbits
if r.state == V.SET then ...             -- "set": r.value is the stored value
elseif r.state == V.DEFAULT then ...     -- "default_not_set_clientside": the default the game reads
elseif r.state == V.NO_SUCH_VARP then ...
else ... end                             -- "unavailable": lobby, entering the world, bad id, timeout
```

- `:varp(id)` / `:varps(ids)` / `:varbit(id)` return what the game reads: the stored value, the
  default when unset, or `-1` for no value. `:varp_long(id)` gives all 64 bits of a LONG varp,
  whose `value` is only the low 32.
- Defaults come from the game cache through the native host. If it can't confirm one (an older
  `NXTCache.dll`, or the cache still warming up just after attach), the read is still
  `"default_not_set_clientside"` with `value` `0` and `default_verified` false.
- A varbit takes its base variable's state and decodes the base's value, so a varbit over an
  unset base reads the base's default bits, exactly as the game does.

Life points: `ctx.game:local_health()` returns `current, max` from varps 13537 / 13538, or `nil`
while unknown (lobby, entering the world, warm-up, a failed read). The host reads them once per
server tick and caches a known pair, so call it every loop. `:has_local_health()` is false on a
`bwu_host` that predates it. (`self().health` is always 0: the snapshot carries no self HP.)

## Run an example

```powershell
scripts\run_example.ps1 examples\banker.lua   # needs bwu_host on PATH (or $env:BWU_HOST) + a live client
```

## Tests

No game client needed — the suite injects a fake `bwu` surface.

```powershell
scripts\test.ps1        # finds a Lua 5.4 (lua5.4, lua54 or lua) on PATH
# or directly:
lua5.4 spec\run.lua
# or with the host's own Lua 5.4, when no lua is installed:
bwu_host --lua spec\run.lua
```

`bwu_host` needs the Python runtime it was built against on `PATH`, because it embeds both
languages.

## Layout

```
botwithus/   the library (pure Lua; no wire code)
examples/    runnable sample scripts (woodcutter and banker are plugins, manager is self-running)
spec/        unit suite + fake_bwu surface + a tiny runner
tests/live/  live smoke scripts (need a client in the world; not part of the unit suite)
```
