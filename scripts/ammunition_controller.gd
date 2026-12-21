extends RefCounted

const LOADER_STATE := &"m1128_loader"

var spec: Dictionary
var stock: Object
# Keep plain data on the vehicle so reinstalling the rig or reloading mods
# cannot grant fresh ammunition or skip the remaining reload time.
var state: Dictionary
var last_total := -1
var _engaged := false

func setup(vehicle: Node3D, weapon_spec: Dictionary) -> bool:
    spec = weapon_spec
    if spec[&"crew_load_s"] <= 0.0 or spec[&"total_capacity"] < 1 or spec[&"magazine_capacity"] < 1:
        return false
    stock = vehicle.get("hull_ammo")
    if not is_instance_valid(stock) or not stock.get("shells") is int:
        return false

    if vehicle.has_meta(LOADER_STATE):
        state = vehicle.get_meta(LOADER_STATE)
    else:
        if stock.shells_max == 0:
            stock.shells = spec[&"total_capacity"]
        state = {
            "ready": mini(spec[&"magazine_capacity"], stock.shells),
            "cycle_left": 0.0,
            "crew_elapsed": 0.0,
        }
        vehicle.set_meta(LOADER_STATE, state)

    stock.shells_max = spec[&"total_capacity"]
    _sync_stock()
    return true

func _sync_stock() -> void:
    if stock.shells == last_total:
        return

    stock.shells = clampi(stock.shells, 0, stock.shells_max)
    # A native refill adds to the reserve. Only the crew fills the magazine.
    state.ready = mini(state.ready, magazine_limit())
    if stock.shells == state.ready:
        state.crew_elapsed = 0.0
    last_total = stock.shells

func can_fire() -> bool:
    if state.ready <= 0 or state.cycle_left > 0.0 or stock.shells <= 0:
        return false
    return not stock.has_method("can_main") or stock.call("can_main")

func record_live_shot(total_before_launch: int) -> void:
    # The projectile may have already charged the vehicle on launch.
    if stock.shells == total_before_launch:
        if stock.has_method("spent_main"):
            stock.call("spent_main")
        if stock.shells == total_before_launch:
            push_warning("M1128 spent_main did not charge a shell. Using direct deduction.")
            stock.shells -= 1
    state.ready -= 1
    state.cycle_left = spec[&"cycle_s"] if state.ready > 0 else 0.0
    if state.ready == 0:
        state.crew_elapsed = 0.0
    _sync_stock()

func magazine_limit() -> int:
    return mini(spec[&"magazine_capacity"], stock.shells)

func magazine_transfer_paused() -> bool:
    return _engaged and state.ready > 0

func advance(delta: float, engaged: bool) -> void:
    _engaged = engaged
    _sync_stock()
    state.cycle_left = maxf(0.0, state.cycle_left - delta)

    # Pause partial top-ups during combat. An empty gun always needs a
    # full crew transfer followed by a separate autoloader cycle.
    if magazine_transfer_paused():
        return

    var limit := magazine_limit()
    if state.ready >= limit:
        return

    state.crew_elapsed += delta
    while state.crew_elapsed >= spec[&"crew_load_s"]:
        state.crew_elapsed -= spec[&"crew_load_s"]
        state.ready += 1
        if state.ready == 1:
            state.cycle_left = maxf(0.0, spec[&"cycle_s"] - state.crew_elapsed)

        if engaged or state.ready == limit:
            state.crew_elapsed = 0.0
            break
