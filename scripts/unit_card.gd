extends RefCounted

# HullCard draws a dictionary provided by Dossier. Only replace our copy
# while the card and the single selected vehicle have the same instance ID.
const READOUT_PATH := "res://scripts/ui/hull_readout.gd"
var readout: Script = load(READOUT_PATH)
var portrait: Texture2D
var card: Control
var original: Dictionary = {}
var displayed: Dictionary = {}
var last_values := []

func restore() -> void:
    if is_instance_valid(card) and not original.is_empty() and is_same(card.get("vm"), displayed):
        card.call("show_hull", original)
    card = null
    original = {}
    displayed = {}
    last_values.clear()

func update(game: Node, host: Node3D, loader, rider_bay: Node3D, marker: StringName) -> void:
    var command = game.get("command") if is_instance_valid(game) else null
    var selected = command.get("selected_vehicles") if is_instance_valid(command) else null
    if not selected is Array or selected.size() != 1 or not is_instance_valid(selected[0]):
        if card != null:
            restore()
        return
    var vehicle := selected[0] as Node3D
    if not is_instance_valid(vehicle) or not vehicle.get_meta(marker, false) or vehicle.get("dead"):
        if card != null:
            restore()
        return
    var dossier = command.get("_dossier")
    var current := dossier.get("_hull_card") as Control if is_instance_valid(dossier) else null
    if not is_instance_valid(current) or not current.is_visible_in_tree() or not current.has_method("show_hull"):
        restore()
        return
    var data = current.get("vm")
    if not data is Dictionary or data.get("id") != vehicle.get_instance_id():
        restore()
        return
    if card != current:
        restore()
        card = current
    # Native refreshes can replace the dictionary without changing selection.
    var refreshed := not is_same(data, displayed)
    if refreshed:
        original = data
    if vehicle != host or loader == null or not is_instance_valid(loader.stock) or loader.stock != vehicle.get("hull_ammo"):
        loader = null
    var bay = rider_bay if vehicle == host and is_instance_valid(rider_bay) and vehicle.get("bay") == rider_bay else null
    # Let native refreshes supply crew, status, and toggle changes. Between
    # refreshes only rebuild the weapon rows when their inputs change.
    var values := [vehicle.get("_mg_belt"), vehicle.get("_mg_reload"), bay.get("on_top").size() if bay != null else -1]
    if loader != null:
        values.append_array([loader.stock.shells, loader.stock.stow, loader.state.ready,
            loader.state.cycle_left, loader.state.crew_elapsed, loader.magazine_transfer_paused()])
    if not refreshed and values == last_values:
        return
    last_values = values
    var view := original.duplicate()
    view["name"] = "M1128"
    view["kicker"] = ["MOBILE GUN SYSTEM"]
    view["arms"] = _arms(vehicle, loader, bay)
    if portrait != null:
        view["photo"] = portrait
    card.call("show_hull", view)
    displayed = card.get("vm")

func _arms(vehicle: Node3D, loader, bay: Node3D) -> Array:
    var rows := []
    if loader != null:
        _append_cannon(rows, loader)
    else:
        rows.append({"word": "MAGAZINE RELOAD", "arm": 3, "say": "INACTIVE", "tone": 1})

    # Reuse the game's active belt fraction, changing flag and stowed belt
    # calculation. Both guns draw from the same stock, so keep one BELTS row.
    var native_rows: Array = original.get("arms", [])
    if readout != null and is_instance_valid(vehicle.get("hull_ammo")):
        var stores = readout.call("stores", vehicle)
        native_rows = readout.call("arms", vehicle, stores)
    for row in native_rows:
        var arm = row.get("arm")
        if arm == 3 and bay != null and row.get("word") == "CABIN":
            continue
        if arm == 1 and loader != null and loader.spec.get(&"coax", false):
            var coax: Dictionary = row.duplicate()
            coax["word"] = "COAXIAL MG"
            rows.append(coax)
        rows.append(row)
    if bay != null:
        rows.append({"word": "RIDERS", "arm": 3, "tone": 1,
            "say": "%d / %d" % [bay.get("on_top").size(), bay.call("top_capacity")]})
    return rows

func _append_cannon(rows: Array, loader) -> void:
    var state: Dictionary = loader.state
    var spec: Dictionary = loader.spec
    var total := int(loader.stock.shells)
    var ready := mini(state.ready, total)
    var cycle := float(spec[&"cycle_s"])
    if ready == 0 and total > 0:
        rows.append({"word": "MAIN GUN", "arm": 3, "say": "WAITING FOR MAGAZINE", "tone": 1})
    else:
        rows.append({"word": "MAIN GUN", "arm": 0, "left": state.cycle_left if total > 0 else 0.0,
            "full": cycle, "empty": total == 0})
    rows.append({"word": "MAIN GUN MAGAZINE", "arm": 2, "look": 1, "n": ready,
        "max": spec[&"magazine_capacity"], "fill": 0.0})
    if ready >= loader.magazine_limit():
        var status := "FULL" if ready == int(spec[&"magazine_capacity"]) else "NO RESERVE"
        rows.append({"word": "MAGAZINE RELOAD", "arm": 3, "say": status, "tone": 1})
    elif loader.magazine_transfer_paused():
        rows.append({"word": "MAGAZINE RELOAD", "arm": 3, "say": "PAUSED", "tone": 1})
    else:
        var transfer := float(spec[&"crew_load_s"])
        rows.append({"word": "MAGAZINE RELOAD", "arm": 0,
            "left": maxf(0.0, transfer - state.crew_elapsed), "full": transfer, "empty": false})
    rows.append({"word": "ROUNDS", "arm": 2, "look": 1, "n": total,
        "max": loader.stock.shells_max, "fill": 0.0})
