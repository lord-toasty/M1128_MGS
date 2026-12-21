extends RefCounted

signal delivered(vehicle: Node3D)

const FACTORY := 1
const STRYKER := 19
const TICKET := &"m1128_factory_ticket"

var _api
var _submitting := false

var spec: Dictionary

# Each factory owns its pending receipts. The game still owns order,
# billing, refunds and the physical queue. Only _buy may add a receipt.
# A receipt key is [paid supply/crew vector, paying force]. Identical
# purchases share a count, so cancelling any one of them works.
var _watched := {} # factory instance ID -> factory, elapsed clock, prior exits

# The game drives the facility clock. Scale only positive ticks on our
# validated paid head, so pause, starvation and cancellation stay native.
func _build_seconds(fac) -> float:
    var seconds := float(spec[&"build_s"])
    if seconds > 0.0 and fac.get("_cycle_t") is float:
        return maxf(0.1, seconds)
    return maxf(0.1, float(fac.call("cycle_time")))

func _adjust_clocks() -> void:
    if _watched.is_empty() or spec[&"build_s"] <= 0.0:
        return
    var game = _solo_blue()
    if game == null:
        return
    for watch in _watched.values():
        var fac = watch.factory
        if not _our_factory(fac, game):
            continue
        var at = fac.get("_cycle_t")
        if not at is float or is_equal_approx(at, watch.elapsed):
            continue
        var advance: float = at - watch.elapsed
        watch.elapsed = at
        if advance <= 0.0 or not _owns_head(fac) or not fac.call("supplied"):
            continue
        var native := float(fac.call("cycle_time"))
        if native > 0.0:
            watch.elapsed = clampf(at + advance * (native / _build_seconds(fac) - 1.0), 0.0, native)
            fac.set("_cycle_t", watch.elapsed)

var _art: Texture2D
var _last_view := {}

var card: Button
var _wait := 0.0

# Stock and MGS both train kind 19. Filter the display only. Never edit
# queue, queue_paid, queue_force, or the stock button's input connections.
var _stock_card: Button
var _stock_count := -1

# Both buttons use the native queue display. Count each kind 19 only once.
# With parallel factories, show the furthest running order on each button.
func _queue_view(game, mgs: bool) -> Dictionary:
    var state := {"count": 0, "front": false, "running": false,
        "progress": 0.0, "seconds": 0, "rate": 0.0}
    var force_id = game.get("player_force")
    for fac in game.get("supply").get("facilities"):
        if not _our_factory(fac, game) or not _valid_queue(fac):
            continue
        var counts := _counts(fac)
        if mgs and counts.is_empty():
            continue
        var q = fac.get("queue")
        var paid = fac.get("queue_paid")
        var payers = fac.get("queue_force")
        for i in q.size():
            if q[i] != STRYKER or payers[i] not in [-1, force_id]:
                continue
            if counts.has([paid[i], payers[i]]) != mgs:
                continue
            state.count += 1
            if i != 0:
                continue
            var running: bool = fac.call("supplied")
            var progress := clampf(float(fac.call("progress")), 0.0, 1.0)
            if state.front and ((state.running and not running) or (state.running == running and progress <= state.progress)):
                continue
            var seconds := _build_seconds(fac) if mgs else maxf(0.1, float(fac.call("cycle_time")))
            state.front = true
            state.running = running
            state.progress = progress
            state.seconds = ceili(seconds * (1.0 - progress))
            state.rate = 1.0 / seconds if running else 0.0
    return state

func _correct_stock() -> void:
    # The native sidebar can redraw between our 0.2 s refreshes.
    if _watched.is_empty() or not is_instance_valid(_stock_card):
        return
    if _stock_card.is_queued_for_deletion() or not _stock_card.is_visible_in_tree():
        return
    var shown = _stock_card.get("queued_count")
    if not shown is int or shown <= 0 or shown == _stock_count:
        return
    var game = _solo_blue()
    if game == null or not is_instance_valid(game.get("supply")):
        return
    var command = game.get("command")
    if not is_instance_valid(command):
        return
    var sidebar = command.get("_rts_sidebar")
    if not is_instance_valid(sidebar) or sidebar.get("_category") != 3:
        return
    if _stock_card.get_parent() != sidebar.get("_grid") or _stock_card.get("tool") != 64:
        return
    var filtered := _queue_view(game, false)
    _stock_count = filtered.count
    if shown <= filtered.count:
        return
    var art = _stock_card.get("texture")
    if not art is Texture2D:
        return
    var quote: Dictionary = command.call("ring_item", 64, int(command.call("budget")))
    var view := quote.duplicate(true)
    view["queue"] = filtered
    _stock_card.call("update_view", view, art, filtered, true)

func restore() -> void:
    _stock_count = -1
    _stock_card = null
    if is_instance_valid(card):
        if card.get_parent():
            card.get_parent().remove_child(card)

        card.queue_free()

    card = null
    _last_view.clear()

func _install(api, sidebar, source: Button) -> void:
    restore()

    if _art == null:
        _art = api.load_texture(
            "assets/portraits/m1128_factory_card.png"
        )

    if _art == null:
        api.log_warn("M1128 card | Missing artwork")
        return

    var grid = source.get_parent()

    card = source.get_script().new()
    card.name = "M1128Purchase"
    card.pressed.connect(_buy)

    card.custom_minimum_size = source.custom_minimum_size
    card.size_flags_horizontal = source.size_flags_horizontal
    card.size_flags_vertical = source.size_flags_vertical

    card.call("initialise", sidebar.get("_look"))

    grid.add_child(card)
    grid.move_child(card, source.get_index() + 1)

    card.disabled = true

func _refresh(api, game, command) -> void:
    var net = game.get("supply")

    if not is_instance_valid(net):
        restore()
        return

    var team = api.get_player_team()
    var force_id = game.get("player_force")
    var budget := int(command.call("budget"))

    # Get actual native crew from this quote, including ruleset changes.
    var stock: Dictionary = command.call("ring_item", 64, budget)
    var crew := int(stock.get("men", spec[&"native_crew_fallback"]))
    # Check available manpower
    var enough_men := true

    if net.call("manpower_enabled"):
        enough_men = net.call(
            "has_men",
            team,
            crew,
            force_id
        )

    # Check native restrictions independently
    # of the Stryker's supply price
    if budget < int(stock["cost"]):
        stock = command.call(
            "ring_item",
            64,
            int(stock["cost"])
        )

    var item := stock.duplicate(true)

    var queue_view := _queue_view(game, true)

    # M1128 purchase information
    item["name"] = "M1128 MGS"
    item["note"] = "Stryker Mobile Gun System"
    item["cost"] = spec[&"supply_cost"]
    item["was"] = spec[&"supply_cost"]
    item["men"] = crew
    item["current"] = false
    item["queue"] = queue_view
    item["roll"] = ""

    # M1128 affordability
    if budget < spec[&"supply_cost"]:
        item["ok"] = false
        item["why"] = "CAN'T AFFORD"

    elif not enough_men:
        item["ok"] = false
        item["why"] = "NEED CREW"

    # A queue count or active clock is informational. Check the NEXT order.
    if item.get("ok", false):
        var fac = _producer(game, command)
        if not is_instance_valid(fac):
            item["ok"] = false
            item["why"] = "NO FACTORY"
        elif int(stock["cost"]) == int(spec[&"supply_cost"]) or _conflicting_order(fac):
            item["ok"] = false
            item["why"] = "PRICE CONFLICT"

    # Only redraw when something changes
    if item == _last_view:
        return

    _last_view = item.duplicate(true)

    card.call("update_view", item, _art, queue_view, true)

    card.disabled = not item.get("ok", false)

func update(api, delta: float) -> void:
    _adjust_clocks()
    _correct_stock()
    _wait -= delta

    if _wait > 0.0:
        return

    _wait = 0.2
    _stock_count = -1

    _api = api
    var game = _solo_blue()
    if game == null:
        shutdown()
        return

    # A purchase survives closing the Vehicles tab.
    _sync_tickets(game)

    var command = game.get("command")

    var sidebar = command.get("_rts_sidebar") if is_instance_valid(command) else null

    # Vehicles tab only
    if not is_instance_valid(sidebar) or sidebar.get("_category") != 3:
        restore()
        return

    var grid = sidebar.get("_grid") as GridContainer

    if not is_instance_valid(grid):
        restore()
        return

    # Locate the native Stryker card
    for source in grid.get_children():
        if not source is Button or source.is_queued_for_deletion() or is_same(source, card):
            continue

        if source.get("tool") != 64:
            continue

        # Our card is already installed correctly
        var installed := is_instance_valid(card) and not card.is_queued_for_deletion()

        if not installed or card.get_parent() != grid or card.get_index() != source.get_index() + 1:
            _install(api, sidebar, source)

        if is_instance_valid(card):
            _stock_card = source
            _refresh(api, game, command)
            _correct_stock()

        return

    restore()

# A ticket belongs to a factory, independently of the visible Vehicles tab.
# The native queue still owns payment, cancellation, production and departure.
func _solo_blue():
    if _api == null or not _api.is_in_match() or _api.is_online_mp() or _api.is_solo_split_active():
        return null
    var game = _api.get_game()
    if not is_instance_valid(game) or game.get("match_over"):
        return null
    if game.call("faction_of", _api.get_player_team()) != 0:
        return null
    return game

func _producer(game, command):
    var team = _api.get_player_team()
    var force_id = game.get("player_force")
    var net = game.get("supply")
    var wanted = command.get("selected_facility")
    if not is_instance_valid(wanted) or wanted.get("kind") != FACTORY:
        wanted = null
    var fac = net.call("producer", team, FACTORY, true, false, force_id, false, wanted)
    if not is_instance_valid(fac) or fac.get("team") != team or fac.get("kind") != FACTORY:
        return null
    if fac.get("force") != -1 and fac.get("force") != force_id:
        return null
    if not fac.get("built") or fac.get("hp") <= 0 or not fac.call("supplied"):
        return null
    return fac

func _counts(fac) -> Dictionary:
    var ticket: Dictionary = fac.get_meta(TICKET, {})
    return ticket.get("counts", {})

func _valid_queue(fac) -> bool:
    var n: int = fac.get("queue").size()
    return fac.get("queue_paid").size() == n and fac.get("queue_force").size() == n

func _our_factory(fac, game) -> bool:
    return (is_instance_valid(fac) and fac.get("kind") == FACTORY
        and fac.get("team") == _api.get_player_team() and fac.get("hp") > 0
        and fac.get("force") in [-1, game.get("player_force")])

func _owns_head(fac) -> bool:
    var q = fac.get("queue")
    if q.is_empty() or q[0] != STRYKER or not _valid_queue(fac):
        return false
    return _counts(fac).has([fac.get("queue_paid")[0], fac.get("queue_force")[0]])

func _exits(fac) -> Dictionary:
    var result := {}
    for entry in fac.get("_departures"):
        var v = entry.get_ref() if entry is WeakRef else entry
        if is_instance_valid(v) and v is Node3D and v.get("kind") == STRYKER:
            result[v.get_instance_id()] = v
    return result

func _watch(fac) -> void:
    var id = fac.get_instance_id()
    if _watched.has(id):
        return
    var at = fac.get("_cycle_t")
    _watched[id] = {"factory": fac, "elapsed": at if at is float else 0.0,
        "prior": _exits(fac).keys()}
    if not fac.is_connected("produced", _produced):
        fac.connect("produced", _produced)

func _forget(id: int, clear: bool = true) -> void:
    var fac = _watched[id].factory
    if is_instance_valid(fac):
        if fac.is_connected("produced", _produced):
            fac.disconnect("produced", _produced)
        if clear and fac.has_meta(TICKET):
            fac.remove_meta(TICKET)
    _watched.erase(id)

func shutdown() -> void:
    # Paid orders remain on the native factories through a mod reload.
    for id in _watched.keys():
        _forget(id, false)
    _api = null
    restore()

func _sync_tickets(game) -> void:
    var net = game.get("supply")
    if not is_instance_valid(net):
        return
    var factories = net.get("facilities")
    for id in _watched.keys():
        var fac = _watched[id].factory
        if not _our_factory(fac, game) or not factories.has(fac) or not fac.has_meta(TICKET):
            _forget(id)

    for fac in factories:
        if not _our_factory(fac, game) or not fac.has_meta(TICKET):
            continue
        var t: Dictionary = fac.get_meta(TICKET)
        if t.get("team") != fac.get("team"):
            fac.remove_meta(TICKET)
            continue
        # Accept one pending order from the previous version during F9.
        if not t.has("counts") and t.has("paid") and t.has("payer"):
            t = {"team": t.team, "counts": {[t.paid, t.payer]: 1}}
            fac.set_meta(TICKET, t)
        if not _valid_queue(fac):
            continue
        var counts := _counts(fac)
        var actual := {}
        var q = fac.get("queue")
        var paid = fac.get("queue_paid")
        var forces = fac.get("queue_force")
        for i in q.size():
            if q[i] == STRYKER:
                var key := [paid[i], forces[i]]
                if counts.has(key):
                    actual[key] = actual.get(key, 0) + 1
        for key in counts.keys():
            var remaining: int = actual.get(key, 0)
            if remaining > counts[key]:
                # Stock now has an indistinguishable receipt. Never guess.
                _api.log_warn("M1128 receipt collision. Leaving these chassis stock.")
                counts.erase(key)
            elif remaining == 0:
                counts.erase(key)
            else:
                counts[key] = remaining
        if not counts.is_empty():
            _watch(fac)
        elif _watched.has(fac.get_instance_id()):
            _forget(fac.get_instance_id())
        else:
            fac.remove_meta(TICKET)

func _conflicting_order(fac) -> bool:
    if not _valid_queue(fac):
        return true
    var counts := _counts(fac)
    var q = fac.get("queue")
    var paid = fac.get("queue_paid")
    var payers = fac.get("queue_force")
    for i in q.size():
        if q[i] == STRYKER and is_equal_approx(paid[i].x, float(spec[&"supply_cost"])) \
                and not counts.has([paid[i], payers[i]]):
            return true
    return false

func _buy() -> void:
    var game = _solo_blue()
    if game == null or _submitting or not is_instance_valid(card) or card.is_queued_for_deletion():
        return
    _sync_tickets(game)
    var command = game.get("command")
    var sidebar = command.get("_rts_sidebar") if is_instance_valid(command) else null
    var net = game.get("supply")
    if not is_instance_valid(net) or not is_instance_valid(sidebar) or sidebar.get("_category") != 3:
        return
    if card.get_parent() != sidebar.get("_grid"):
        return
    # Recheck this frame. A displayed quote can be up to 0.2 seconds old.
    _refresh(_api, game, command)
    if not _last_view.get("ok", false):
        return
    var fac = _producer(game, command)
    if not is_instance_valid(fac) or _conflicting_order(fac):
        return
    var team = _api.get_player_team()
    var force_id = game.get("player_force")
    var cap = load("res://scripts/logistics/army_cap.gd")
    if cap == null or not cap.call("fits", net, team, cap.call("weight_of", FACTORY, STRYKER), force_id, true):
        _api.notify("No army capacity for the M1128.")
        return

    var slot: int = fac.get("queue").size()
    _submitting = true
    # This single native transaction spends supply and crew AND queues the hull.
    var accepted = net.call("train_at", team, fac, STRYKER, float(spec[&"supply_cost"]))
    _submitting = false
    if not accepted:
        _api.notify("Factory declined the M1128 order.")
        return

    var queue = fac.get("queue")
    var paid = fac.get("queue_paid")
    var payers = fac.get("queue_force")
    if queue.size() != slot + 1 or queue[slot] != STRYKER \
            or paid.size() != queue.size() or payers.size() != queue.size() \
            or not is_equal_approx(paid[slot].x, float(spec[&"supply_cost"])):
        _api.log_warn("M1128 order | unexpected receipt: %s %s %s" % [queue, paid, payers])
        _api.notify("Check the stock queue. Order could not be identified.", "warn")
        return

    var ticket: Dictionary = fac.get_meta(TICKET, {"team": team, "counts": {}})
    var key := [paid[slot], payers[slot]]
    ticket.counts[key] = ticket.counts.get(key, 0) + 1
    fac.set_meta(TICKET, ticket)
    _watch(fac)
    _stock_count = -1
    _api.notify("M1128 queued.")
    _correct_stock()
    _refresh(_api, game, command)

func _produced(fac, kind, unit) -> void:
    if not is_instance_valid(fac) or not _watched.has(fac.get_instance_id()):
        return
    var id = fac.get_instance_id()
    var game = _solo_blue()
    if game == null or not _our_factory(fac, game):
        _forget(id)
        return

    # Snapshot every departure, including ordinary M1130s. Two vehicles can
    # roll out before the UI refreshes or while an older hull is still leaving.
    var watch = _watched[id]
    var previous = watch.prior
    var exits := _exits(fac)
    watch.prior = exits.keys()
    watch.elapsed = 0.0
    _stock_count = -1
    _wait = 0.0

    var counts := _counts(fac)
    var payer = fac.get("last_force")
    var key := [fac.get("last_paid"), payer]
    if kind != FACTORY or unit != STRYKER or not counts.has(key):
        return

    # Consume exactly one receipt even if this departure is ambiguous.
    # An unclaimed receipt must never convert a later stock delivery.
    counts[key] -= 1
    if counts[key] <= 0:
        counts.erase(key)
    if counts.is_empty():
        _forget(id)

    var matches := []
    for vehicle_id in exits:
        if previous.has(vehicle_id):
            continue
        var v = exits[vehicle_id]
        if v.get("dead") or v.get("team") != fac.get("team") or not v.call("factory_departing"):
            continue
        if payer >= 0 and v.get("force") != payer:
            continue
        if _api.get_vehicles().has(v):
            matches.append(v)
    if matches.size() != 1:
        _api.log_warn("M1128 delivery | expected one new chassis, got %d" % matches.size())
        _api.notify("Could not identify the chassis. Check the stock Stryker.", "warn")
        return
    delivered.emit(matches[0])
