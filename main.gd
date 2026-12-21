extends Node

# Edit M1128 balance here, then reload and test with a new purchase.
# Supply is paid once via train_at. Native kind 19 sets crew, hull stats,
# army weight and roof MG damage. Those are not local tuning switches.
const M1128_SPEC := {
    # Factory. Zero seconds follows the game's production speed.
    &"supply_cost": 775,
    &"native_crew_fallback": 3, # UI fallback only, train_at determines actual crew
    &"build_s": 0.0,
    &"deck_seats": 4, # 0..4 physical mounts

    # 105 mm. Multipliers on the live native projectile, not absolute HP.
    &"blast_k": 0.85,
    &"armour_k": 0.85,
    &"infantry_range": 100.0,
    &"lead_limit_deg": 2.5,
    &"auto_fire": true,

    # Turret angles and rates
    &"traverse_deg_s": 45.0,
    &"elevation_deg_s": 25.0,
    &"min_elevation_deg": -5.0,
    &"max_elevation_deg": 15.0,
    &"alignment_deg": 0.5,
    &"chassis_recoil": 0.5,

    # Targeting
    &"min_range": 12.0,
    &"max_range": 210.0,
    &"aim_height": 1.25,
    &"aim_s": 0.85,
    &"scan_s": 0.6,
    &"return_home_s": 6.0,

    # Autoloader
    &"cycle_s": 6.0,
    &"magazine_capacity": 8,
    &"total_capacity": 18,
    &"crew_load_s": 10.0,

    # Roof MG. Zero inherits each native per-vehicle setting.
    &"mg_range": 0.0,
    &"mg_interval_s": 0.0,
    &"mg_reload_s": 0.0,
    &"mg_belt_capacity": 0,

    # Secondary weapons
    &"coax": true,
    &"coax_min_range": 6.0,
    &"coax_range": 70.0, # Native envelope and visibility still apply.
    &"coax_alignment_deg": 1.5,
    &"coax_interval_s": 0.095,
    &"coax_burst": [8, 16],
    &"coax_gap_s": [0.7, 1.6],
}

const KIND_STRYKER: int = 19
const META_M1128: StringName = &"m1128_gun_system_variant"
const META_M1128_CRATE_RACK: StringName = &"m1128_crate_rack"

# Wheel Rig
const WHEEL_MODEL_PATH := "assets/models/M1128Wheels.glb"

const WHEEL_MOUNT_OFFSET := Vector3(0, 0.0103, -0.11)

const WHEEL_RADIUS := 0.5995

const WHEEL_MODEL_ROTATION := Vector3(0, 180, 0)

# Hull Rig
const HULL_MODEL_PATH := "assets/models/M1128Hull.glb"

const STOCK_HULL_MESHES := [
    "Hull",
    "Turret/Mesh",
    "Turret/Gun/Mesh",
    "Ramp/Mesh",
    "AerialL/Mesh",
    "AerialR/Mesh",
    "AerialC/Mesh"
]

# Turret rig
const TURRET_MODEL_PATH := "assets/models/M1128Turret.glb"

const TURRET_CONTROLLER_PATH := "scripts/turret_controller.gd"

# Projectiles
const NATIVE_SHELL_PATH := "res://scripts/weapons/shell.gd"

# Targeting
const TARGETING_CONTROLLER_PATH := "scripts/targeting_controller.gd"
const AMMUNITION_CONTROLLER_PATH := "scripts/ammunition_controller.gd"

# Audio
const AUDIO_FAMILY_CANNON := 5
const CANNON_AUDIO_DB := 0.0

const AUDIO_FAMILY_THUMP := 10

const BOOM_MEDIUM := 1

const THUMP_AUDIO_DB := -6.0
const BOOM_AUDIO_DB := -10.0
const BOOM_SIZE := 1.0

var _vehicle: Node3D

var _api = null

var _wheel_rig: Node3D

var _hull_rig: Node3D
var _rider_bay: Node3D
var _original_bay_script: Script
var _rider_script: Script
var _original_deck_only := false

var _hidden_stock_meshes: Array[MeshInstance3D] = []

var _antenna_links: Array = []

var _turret_controller

var _targeting_controller
var _mg_original := {}
var _marker
var _marker_wait := 0.0
var _unit_card
var _factory_card
const FACTORY_BUILT := &"m1128_factory_built"
var _factory_host := false
var _unloading := false

func _mod_init(api) -> void:
    _api = api
    process_priority = 100
    var mark_script = api.load_script("scripts/vehicle_marker.gd")
    if mark_script != null:
        _marker = mark_script.new()
        _marker.art = api.load_texture("assets/icons/m1128_mark.png")
    var card_script = api.load_script("scripts/unit_card.gd")
    if card_script != null:
        _unit_card = card_script.new()
        _unit_card.portrait = api.load_texture("assets/portraits/m1128_unit_portrait.png")
    else:
        _api.log_warn("M1128 card unavailable. Keeping Defilade's stock card.")

    # Factory purchase card
    var factory_script = api.load_script(
        "scripts/factory_card.gd"
    )

    if factory_script != null:
        _factory_card = factory_script.new()
        _factory_card.spec = M1128_SPEC
        _factory_card.delivered.connect(_factory_delivery, CONNECT_DEFERRED)
    else:
        _api.log_warn("M1128 factory card unavailable.")

func _mod_unload() -> void:
    _unloading = true
    if _marker != null:
        _marker.restore()
    if _factory_card != null:
        _factory_card.shutdown()

    _remove_wheel_rig()

    for vehicle in _api.get_vehicles():
        if is_instance_valid(vehicle):
            _release_factory_rig(vehicle)
            _restore_m1128_crates(vehicle)

func _mod_ready(api) -> void:
    if not api.is_in_match():
        return

    for vehicle in api.get_vehicles():
        if not is_instance_valid(vehicle):
            continue

        if vehicle.get_meta(FACTORY_BUILT, false):
            _factory_delivery(vehicle)
            continue
        if _is_m1128(vehicle):
            _disable_m1128_crates(vehicle)

func _is_m1128(vehicle: Object) -> bool:
    return vehicle.get_meta(META_M1128, false)

func _disable_m1128_crates(vehicle: Node3D) -> void:
    if _api.is_online_mp() or vehicle.has_meta(META_M1128_CRATE_RACK):
        return

    var rack := vehicle.get("crates") as Node3D
    if not is_instance_valid(rack):
        return

    vehicle.set_meta(META_M1128_CRATE_RACK, {
        "rack": rack,
        "stock": rack.get("stock"),
        "cap": rack.get("cap"),
        "visible": rack.visible,
    })
    rack.set("stock", 0)
    rack.set("cap", 0)
    rack.hide()
    vehicle.set("crates", null)

func _restore_m1128_crates(vehicle: Node3D) -> void:
    if not vehicle.has_meta(META_M1128_CRATE_RACK):
        return

    var saved: Dictionary = vehicle.get_meta(META_M1128_CRATE_RACK)
    vehicle.remove_meta(META_M1128_CRATE_RACK)
    var rack = saved["rack"]
    if is_instance_valid(rack) and vehicle.get("crates") == null:
        rack.set("cap", saved["cap"])
        rack.set("stock", saved["stock"])
        rack.visible = saved["visible"]
        vehicle.set("crates", rack)

func _initialize_m1128(vehicle: Node3D) -> void:
    vehicle.set_meta(META_M1128, true)

    _disable_m1128_crates(vehicle)

func _process(_delta: float) -> void:
    if _api == null:
        return

    if _factory_host:
        _update_antennas()
        return

    if _factory_card != null:
        _factory_card.update(_api, _delta)

    _marker_wait -= _delta
    if _marker != null and _marker_wait <= 0.0:
        _marker_wait = 0.2
        _marker.update(_api)

    if _unit_card != null:
        var game = _api.get_game() if _api.is_in_match() and not _api.is_online_mp() else null
        var owner_rig = _selected_runtime(game)
        var targeting = owner_rig._targeting_controller
        var loader = targeting.ammunition if is_instance_valid(targeting) else null
        _unit_card.update(game, owner_rig._vehicle, loader, owner_rig._rider_bay, META_M1128)

func _install_wheels(vehicle: Node3D) -> void:
    var model = vehicle.get("_pose_model") as Node3D

    if not is_instance_valid(model):
        _api.log_error("Vehicle model missing")
        return

    var gear = model.get_node_or_null("Gear") as MeshInstance3D

    if not is_instance_valid(gear):
        _api.log_error("Native gear missing")
        return

    var rig: Node3D = _api.load_gltf(WHEEL_MODEL_PATH)

    if rig == null:
        _api.log_error("Unable to load wheel rig.")
        return

    var steering = rig.find_children(
        "Steer_*", "Node3D", true, false
    )

    var rolling = rig.find_children(
        "Roll_*", "Node3D", true, false
    )

    if steering.size() != 4 or rolling.size() != 8:
        _api.log_error("Invalid wheel hierarchy.")
        rig.free()
        return

    var controller_script = _api.load_script(
        "scripts/wheel_controller.gd"
    )

    if controller_script == null:
        _api.log_error("Failed to load wheel controller.")
        rig.free()
        return

    rig.name = "M1128WheelRig"

    rig.position = WHEEL_MOUNT_OFFSET
    rig.rotation_degrees = WHEEL_MODEL_ROTATION

    model.add_child(rig)

    var controller = controller_script.new()
    controller.name = "WheelController"

    rig.add_child(controller)

    controller.setup(vehicle, rig, rolling, WHEEL_RADIUS)

    rig.set_meta("stock_visible", gear.visible)

    gear.hide()

    _wheel_rig = rig

    _vehicle = vehicle

func _remove_wheel_rig() -> void:
    _remove_hull_rig()

    if not is_instance_valid(_wheel_rig):
        return

    var model = _wheel_rig.get_parent()
    var gear = model.get_node_or_null("Gear") as MeshInstance3D

    if is_instance_valid(gear):
        gear.visible = _wheel_rig.get_meta("stock_visible", true)

    model.remove_child(_wheel_rig)
    _wheel_rig.queue_free()

    _wheel_rig = null
    _vehicle = null

func _install_hull() -> void:
    if not _api.is_in_match() or _api.is_online_mp():
        return

    if is_instance_valid(_hull_rig) or not is_instance_valid(_wheel_rig):
        return

    var model = _wheel_rig.get_parent()

    var sprung = model.get_node_or_null("Sprung") as Node3D

    if not is_instance_valid(sprung):
        _api.log_error("Sprung node missing.")
        return

    var rig: Node3D = _api.load_gltf(HULL_MODEL_PATH)

    if rig == null:
        _api.log_error("Failed to load M1128 hull.")
        return

    rig.name = "M1128HullRig"

    rig.transform = _wheel_rig.transform

    sprung.add_child(rig)

    _hull_rig = rig

    _hide_stock_hull(sprung)

    _setup_antennas(sprung)

    if not _install_rider_bay(_vehicle, rig):
        _api.log_warn("M1128 deck seating unavailable.")

func _change_bay_script(bay: Node3D, replacement: Script, base: Script) -> bool:
    var state := {}
    for prop in base.get_script_property_list():
        if prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
            state[prop.name] = bay.get(prop.name)
    bay.set_script(replacement)
    for key in state:
        bay.set(key, state[key])
    return bay.get_script() == replacement

func _install_rider_bay(host: Node3D, hull: Node3D) -> bool:
    if not _api.is_in_match() or _api.is_online_mp() or not is_instance_valid(host):
        return false
    if not _is_m1128(host) or host.get("kind") != KIND_STRYKER or host.get("dead"):
        return false
    if not is_instance_valid(hull) or not host.is_ancestor_of(hull):
        return false
    var bay := host.get("bay") as Node3D
    if not is_instance_valid(bay) or bay.get("vehicle") != host:
        return false
    if is_instance_valid(_rider_bay):
        return bay == _rider_bay and bay.get_script() == _rider_script
    var base: Script = bay.get_script()
    if base == null or base.resource_path != "res://scripts/vehicles/troop_bay.gd":
        _api.log_warn("M1128 riders skipped: unexpected bay script.")
        return false
    if bay.call("aboard") != 0 or bay.call("has_claims") or not bay.get("_moving").is_empty() or not bay.get("_exit_queue").is_empty():
        return false
    var custom := _api.load_script("scripts/rider_bay.gd") as Script
    if custom == null or not custom.can_instantiate() or custom.get_base_script() != base:
        _api.log_warn("M1128 rider script unavailable.")
        return false
    _original_deck_only = bay.get("deck_only")
    _original_bay_script = base
    _rider_script = custom
    _rider_bay = bay
    if not _change_bay_script(bay, custom, base):
        _restore_rider_bay()
        return false
    bay.set("rider_hull", hull)
    bay.set("seat_limit", clampi(M1128_SPEC[&"deck_seats"], 0, 4))
    bay.set("deck_only", true)
    var capacity: int = bay.call("top_capacity")
    var slots: Array = bay.call("_top_slots")
    if (bay.call("inside_capacity") != 0 or capacity < 0 or slots.size() != capacity
            or bay.call("plan").size() != capacity or bay.get("vehicle") != host):
        _restore_rider_bay()
        return false
    return true

func _restore_rider_bay() -> void:
    if is_instance_valid(_rider_bay) and _rider_bay.get_script() == _rider_script:
        _change_bay_script(_rider_bay, _original_bay_script, _original_bay_script)
        _rider_bay.set("deck_only", _original_deck_only)
    _rider_bay = null
    _rider_script = null
    _original_bay_script = null

func _hide_stock_hull(sprung: Node3D) -> void:
    _hidden_stock_meshes.clear()

    for path in STOCK_HULL_MESHES:
        var mesh = sprung.get_node_or_null(path) as MeshInstance3D

        if not is_instance_valid(mesh):
            _api.log_warn("Missing stock mesh: " + path)
            continue

        if mesh.visible:
            _hidden_stock_meshes.append(mesh)
            mesh.hide()

func _remove_hull_rig() -> void:
    if _unit_card != null:
        _unit_card.restore()
    _restore_roof_mg()
    _restore_rider_bay()
    _turret_controller = null
    _targeting_controller = null
    _antenna_links.clear()

    for mesh in _hidden_stock_meshes:
        if is_instance_valid(mesh):
            mesh.show()

    _hidden_stock_meshes.clear()

    if is_instance_valid(_hull_rig):
        var parent = _hull_rig.get_parent()

        if parent != null:
            parent.remove_child(_hull_rig)

        _hull_rig.queue_free()

    _hull_rig = null

func _setup_antennas(sprung: Node3D) -> void:
    _link_antenna(
        sprung,
        "AerialL",
        "vehicle#antenna_02_81",
        Vector3(0.98243, 2.04426, -3.70393)
    )

    _link_antenna(
        sprung,
        "AerialR",
        "vehicle#antenna_01_80",
        Vector3(-0.98167, 2.04210, -3.71367)
    )

func _link_antenna(
    sprung: Node3D,
    source_name: String,
    mesh_name: String,
    mount: Vector3
) -> void:

    var source = sprung.get_node_or_null(source_name) as Node3D

    var mesh = _hull_rig.find_child(
        mesh_name, true, false
    ) as Node3D

    if not is_instance_valid(source):
        _api.log_warn("Missing aerial: " + source_name)
        return

    if not is_instance_valid(mesh):
        _api.log_warn("Missing antenna: " + mesh_name)
        return

    var pivot = Node3D.new()

    pivot.name = "Pivot_" + source_name

    _hull_rig.add_child(pivot)

    pivot.position = mount
    pivot.global_basis = sprung.global_basis

    mesh.reparent(pivot, true)

    _antenna_links.append({
        "source": source,
        "pivot": pivot
    })

func _update_antennas() -> void:
    for link in _antenna_links:
        if not is_instance_valid(link.source):
            continue

        if not is_instance_valid(link.pivot):
            continue

        link.pivot.global_basis = link.source.global_basis

func _install_turret() -> void:
    if not _api.is_in_match() or _api.is_online_mp():
        return

    if not is_instance_valid(_hull_rig):
        return

    if is_instance_valid(_turret_controller):
        return

    var rig: Node3D = _api.load_gltf(TURRET_MODEL_PATH)

    if rig == null:
        _api.log_error("Failed to load turret model.")
        return

    var controller_script = _api.load_script(
        TURRET_CONTROLLER_PATH
    )

    if controller_script == null:
        _api.log_error("Failed to load turret controller.")
        rig.free()
        return

    rig.name = "M1128TurretRig"
    rig.transform = Transform3D.IDENTITY

    var controller = controller_script.new()

    controller.name = "TurretController"

    rig.add_child(controller)

    if not controller.setup(rig, M1128_SPEC):
        _api.log_error("Invalid turret hierarchy.")
        rig.free()
        return

    var targeting_script = _api.load_script(
        TARGETING_CONTROLLER_PATH
    )

    var ammunition_script = _api.load_script(AMMUNITION_CONTROLLER_PATH)
    if targeting_script == null or ammunition_script == null:
        _api.log_error("Failed to load M1128 weapon controllers.")
        rig.free()
        return

    var ammunition = ammunition_script.new()

    if not ammunition.setup(_vehicle, M1128_SPEC):
        _api.log_error("M1128 hull_ammo unavailable.")
        rig.free()
        return

    _hull_rig.add_child(rig)
    _turret_controller = controller
    controller.shot_feedback.connect(_on_shot_feedback)
    if not controller.link_machine_gun(_hull_rig.get_parent(), _vehicle):
        _api.log_warn("M1128 roof MG link failed.")
    if M1128_SPEC[&"coax"] and not controller.link_coax(_vehicle):
        _api.log_warn("M1128 coax link failed.")

    var targeting = targeting_script.new()

    targeting.name = "TargetingController"

    targeting.setup(
        _vehicle,
        controller,
        ammunition,
        _api,
        M1128_SPEC
    )

    targeting.auto_fire_enabled = M1128_SPEC[&"auto_fire"]
    rig.add_child(targeting)

    _targeting_controller = targeting

    targeting.fire_requested.connect(_fire_shell)

    var lay_script := load("res://scripts/vehicles/gun_lay.gd") as GDScript
    if not controller.link_native_gun(_vehicle, lay_script):
        _api.log_warn("M1128 native mount unavailable. Keeping custom elevation.")

func _on_shot_feedback(
    origin: Vector3,
    direction: Vector3,
    heading: float
) -> void:

    if not is_instance_valid(_vehicle):
        return

    if not _api.is_in_match() or _api.is_online_mp():
        return

    var pitch_impulse = (
        cos(heading) * M1128_SPEC[&"chassis_recoil"]
    )

    var roll_impulse = (
        sin(heading) * M1128_SPEC[&"chassis_recoil"]
    )

    _vehicle.set("_ride_still", false)

    _vehicle.call(
        "ride_kick",
        pitch_impulse,
        roll_impulse
    )

    _play_muzzle_effects(origin, direction)

func _play_muzzle_effects(
    origin: Vector3,
    direction: Vector3
) -> void:

    var game = _api.get_game()

    if not is_instance_valid(game):
        return

    if game.has_method("muzzle_blast_ready"):
        var ready = game.call(
            "muzzle_blast_ready",
            &"tank"
        )

        if ready and game.has_method("spawn_muzzle_blast"):
            game.call(
                "spawn_muzzle_blast",
                origin,
                direction,
                1.0,
                &"tank"
            )

    if game.has_method("spawn_barrel_smoke"):
        game.call(
            "spawn_barrel_smoke",
            origin,
            direction,
            1.0
        )

func _fire_shell(fire_direction: Vector3) -> void:
    if not _api.is_in_match() or _api.is_online_mp():
        return

    if not is_instance_valid(_vehicle):
        return

    if not is_instance_valid(_turret_controller):
        return

    if _turret_controller.is_busy():
        return

    if not is_instance_valid(_targeting_controller) or _vehicle.get("dead"):
        return

    var ammunition = _targeting_controller.ammunition
    if not ammunition.can_fire():
        return

    if not _is_m1128(_vehicle):
        return

    var game = _api.get_game()

    if not is_instance_valid(game):
        return

    var muzzle: Marker3D = _turret_controller.muzzle

    if not is_instance_valid(muzzle):
        _api.log_error("Missing muzzle marker.")
        return

    var origin = muzzle.global_position
    var direction := fire_direction

    var team: int = _vehicle.get("team")

    var shell_script = load(NATIVE_SHELL_PATH) as GDScript

    if shell_script == null:
        _api.log_error("Native shell script unavailable.")
        return

    if not shell_script.can_instantiate():
        _api.log_error("Cannot instantiate shell script.")
        return

    var shell = shell_script.new()

    if not shell is Node3D:
        _api.log_error("Unexpected shell object.")
        return

    if not shell.has_method("launch"):
        _api.log_error("Shell launch method missing.")
        shell.free()
        return

    game.add_child(shell)

    var total_before_launch: int = ammunition.stock.shells
    shell.call(
        "launch",
        game,
        _vehicle,
        team,
        origin,
        direction
    )

    if is_instance_valid(shell) and shell.get("live"):
        shell.set("blast_k", maxf(0.0, M1128_SPEC[&"blast_k"]))
        shell.set("armour_k", maxf(0.0, M1128_SPEC[&"armour_k"]))
        ammunition.record_live_shot(total_before_launch)
        _targeting_controller.aim_timer = 0.0
        _turret_controller.play_shot_feedback()
        _play_cannon_audio(origin)

func _play_cannon_audio(origin: Vector3) -> void:
    var game = _api.get_game()

    if not is_instance_valid(game):
        return

    var audio = game.get("audio")

    if not is_instance_valid(audio):
        return

    var gunfire = audio.get("gunfire")

    if not is_instance_valid(gunfire):
        return

    if not gunfire.has_method("report"):
        return

    gunfire.call("report", _vehicle.get_instance_id(), AUDIO_FAMILY_CANNON, origin, CANNON_AUDIO_DB)
    gunfire.call("report", _turret_controller.get_instance_id(), AUDIO_FAMILY_THUMP, origin, THUMP_AUDIO_DB)
    if gunfire.has_method("boom"):
        gunfire.call("boom", origin, BOOM_MEDIUM, BOOM_AUDIO_DB, BOOM_SIZE)

func _configure_roof_mg(host: Node3D) -> void:
    var fields := {&"_mg_reach": &"mg_range", &"_mg_iv": &"mg_interval_s",
        &"_mg_rl": &"mg_reload_s", &"_mg_cap": &"mg_belt_capacity"}
    for field in fields:
        var value = M1128_SPEC[fields[field]]
        if value <= 0 or not field in host:
            continue
        var current = host.get(field)
        if typeof(current) != typeof(value):
            continue
        _mg_original[field] = current
        host.set(field, value)
    if _mg_original.has(&"_mg_cap") and host.get("_mg_belt") is int:
        host.set("_mg_belt", mini(host.get("_mg_belt"), host.get("_mg_cap")))

func _restore_roof_mg() -> void:
    if is_instance_valid(_vehicle):
        for field in _mg_original:
            _vehicle.set(field, _mg_original[field])
        if _mg_original.has(&"_mg_cap") and _vehicle.get("_mg_belt") is int:
            _vehicle.set("_mg_belt", mini(_vehicle.get("_mg_belt"), _vehicle.get("_mg_cap")))
    _mg_original.clear()

func _factory_delivery(vehicle: Node3D) -> void:
    if _unloading or not is_instance_valid(vehicle) or vehicle.is_queued_for_deletion():
        return
    if not _api.is_in_match() or _api.is_online_mp() or _api.is_solo_split_active():
        return
    var team = _api.get_player_team()
    var game = _api.get_game()
    if not is_instance_valid(game) or game.call("faction_of", team) != 0:
        return
    if vehicle.get("kind") != KIND_STRYKER or vehicle.get("team") != team or vehicle.get("dead"):
        return
    if vehicle.has_node("M1128Runtime") or not _api.get_vehicles().has(vehicle):
        return

    # Each chassis needs independent state for its gun, rider bay and wheel rig.
    # Only the mod entry point receives _mod_init. These children never register UI.
    var rig = get_script().new()
    rig.name = "M1128Runtime"
    rig._factory_host = true
    rig._api = _api

    vehicle.add_child(rig)
    _initialize_m1128(vehicle)
    rig._install_wheels(vehicle)
    if rig._vehicle == vehicle and is_instance_valid(rig._wheel_rig):
        rig._install_hull()
    if is_instance_valid(rig._hull_rig):
        rig._install_turret()
    if not is_instance_valid(rig._turret_controller) or not is_instance_valid(rig._targeting_controller):
        _release_factory_rig(vehicle)
        _restore_m1128_crates(vehicle)
        vehicle.remove_meta(META_M1128)
        if vehicle.has_meta(FACTORY_BUILT):
            vehicle.remove_meta(FACTORY_BUILT)
        _api.log_error("M1128 assembly failed | stock chassis retained: %s" % vehicle.get_instance_id())
        _api.notify("Rig installation failed. The factory vehicle remains a Stryker.", "warn")
        return
    rig._configure_roof_mg(vehicle)
    vehicle.set_meta(FACTORY_BUILT, true)
    if _marker != null:
        _marker.track(vehicle)

func _release_factory_rig(vehicle: Node3D) -> void:
    var rig = vehicle.get_node_or_null("M1128Runtime")
    if is_instance_valid(rig) and rig.has_method("_remove_wheel_rig"):
        rig._remove_wheel_rig()
        vehicle.remove_child(rig)
        rig.queue_free()

func _selected_runtime(game):
    var command = game.get("command") if is_instance_valid(game) else null
    var selected = command.get("selected_vehicles") if is_instance_valid(command) else null
    if selected is Array and selected.size() == 1 and is_instance_valid(selected[0]):
        var rig = selected[0].get_node_or_null("M1128Runtime")
        if is_instance_valid(rig):
            return rig
    return self
