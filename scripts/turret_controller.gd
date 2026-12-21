extends Node

signal shot_feedback(
    origin: Vector3,
    direction: Vector3,
    heading: float
)

var spec: Dictionary
var elevation_reachable := false

var yaw: Node3D
var pitch: Node3D
var recoil: Node3D
var upper: Node3D
var lower: Node3D
var case_exit: Node3D
var muzzle: Marker3D
var coax_muzzle: Marker3D
var coax_vehicle: Node3D
var native_host: Node3D
var native_mount: Node3D
var native_tip: Marker3D
var native_lay: RefCounted
var previous_yaw: float
var previous_rest: Vector3

var firing_cycle: Tween

# MSG_Rigging.blend in Godot coordinates (X, Z, -Y), relative to TurretYaw.
# The mount hinge is estimated from the shield pins. The bore center is
# measured from the front ring of bone_mg_aa_v_5.
const MG_HINGE := Vector3(-0.91162, 0.72227, 0.77879)
const MG_TIP := Vector3(-0.91162, 0.78225, 1.89516)

var mg_mount: Node3D
var mg_gun: Node3D
var mg_shield: Node3D
var mg_weapon: Node3D
var mg_muzzle: Marker3D
var mg_alt_muzzle: Marker3D
var mg_eject: Marker3D
var mg_gun_rest: Vector3
var mg_shield_bind: Transform3D
var mg_weapon_bind: Transform3D
var mg_originals: Dictionary = {}

func setup(rig: Node3D, weapon_spec: Dictionary) -> bool:
    spec = weapon_spec

    yaw = rig.find_child(
        "TurretYaw", true, false
    ) as Node3D

    pitch = rig.find_child(
        "GunPitch", true, false
    ) as Node3D

    recoil = rig.find_child(
        "GunRecoil", true, false
    ) as Node3D

    upper = rig.find_child(
        "EjectUpper", true, false
    ) as Node3D

    lower = rig.find_child(
        "EjectLower", true, false
    ) as Node3D

    case_exit = rig.find_child(
        "CaseExit", true, false
    ) as Node3D

    for node in [yaw, pitch, recoil, upper, lower, case_exit]:
        if not is_instance_valid(node):
            return false

    muzzle = Marker3D.new()

    muzzle.name = "M1128Muzzle"

    muzzle.position = Vector3(
        0.0016,
        0.03125,
        5.13485
    )

    recoil.add_child(muzzle)

    if spec.get(&"coax", false):
        coax_muzzle = Marker3D.new()

        coax_muzzle.name = "CoaxMuzzle"

        coax_muzzle.position = Vector3(
            0.34432,
            0.29059,
            0.48975
        )

        coax_muzzle.rotation.y = PI

        pitch.add_child(coax_muzzle)

    return true

func link_native_gun(vehicle: Node3D, script: GDScript) -> bool:
    if native_lay != null or script == null or not script.can_instantiate():
        return false
    if vehicle.get("kind") != 19 or not vehicle.get_meta(&"m1128_gun_system_variant", false):
        return false
    for key in ["_turret", "_muzzle", "gun_lay"]:
        if not key in vehicle or vehicle.get(key) != null:
            return false

    # GunLay.make has no kind-19 SPEC. Populate a private instance using the
    # observed Leopard fields, without changing the shared SPEC or vehicle kind.
    var specs: Dictionary = script.get_script_constant_map().get("SPEC", {})
    if not specs.has(7):
        return false
    var lay = script.new()
    if not lay is RefCounted or not lay.has_method("lay") or not lay.has_method("bore"):
        return false
    for key in ["vehicle", "gun", "muzzle", "runner", "rest", "runner_rest", "spec", "elev"]:
        if not key in lay:
            return false
    var config: Dictionary = specs[7].duplicate(true)
    config[&"lo"] = deg_to_rad(spec[&"min_elevation_deg"])
    config[&"hi"] = deg_to_rad(spec[&"max_elevation_deg"])
    config[&"rate"] = deg_to_rad(spec[&"elevation_deg_s"])

    # Defilade looks down -Z. The imported cannon points along +Z. Keep the
    # native pivots separate from the roof MG and the animated recoil mesh.
    native_mount = Node3D.new()
    native_mount.name = "M1128NativeTurret"
    yaw.get_parent().add_child(native_mount)
    native_mount.transform = yaw.transform * Transform3D(Basis(Vector3.UP, PI), Vector3.ZERO)
    var gun := Node3D.new()
    gun.name = "Gun"
    native_mount.add_child(gun)
    gun.position = native_mount.to_local(pitch.global_position)
    native_tip = Marker3D.new()
    native_tip.name = "Muzzle"
    gun.add_child(native_tip)
    native_tip.position = gun.to_local(muzzle.global_position)
    lay.vehicle = vehicle
    lay.gun = gun
    lay.runner = gun
    lay.muzzle = native_tip
    lay.rest = gun.position
    lay.runner_rest = gun.position
    lay.spec = config
    lay.elev = 0.0
    native_lay = lay
    native_host = vehicle
    previous_yaw = vehicle.get("_turret_yaw")
    previous_rest = vehicle.get("_turret_rest_pos")
    vehicle.set("_turret", native_mount)
    vehicle.set("_muzzle", native_tip)
    vehicle.set("_turret_rest_pos", native_mount.position)
    vehicle.set("_turret_yaw", native_mount.rotation.y)
    vehicle.set("gun_lay", lay)
    if vehicle.get("gun_lay") != lay or vehicle.get("_turret") != native_mount or vehicle.get("_muzzle") != native_tip:
        _unlink_native_gun()
        return false
    return true

func _unlink_native_gun() -> void:
    if native_lay == null:
        return
    if is_instance_valid(native_host):
        if native_host.get("gun_lay") == native_lay:
            native_host.set("gun_lay", null)
        if native_host.get("_muzzle") == native_tip:
            native_host.set("_muzzle", null)
        if native_host.get("_turret") == native_mount:
            native_host.set("_turret", null)
            native_host.set("_turret_yaw", previous_yaw)
            native_host.set("_turret_rest_pos", previous_rest)
    if is_instance_valid(native_mount) and not native_mount.is_queued_for_deletion():
        native_mount.queue_free()
    native_lay = null
    native_host = null

func link_coax(vehicle: Node3D) -> bool:
    if not is_instance_valid(coax_muzzle):
        return false
    
    if vehicle.get("_coax_muzzle") != null:
        return false
    
    vehicle.set("_coax_muzzle", coax_muzzle)
    if vehicle.get("_coax_muzzle") != coax_muzzle:
        return false
    
    coax_vehicle = vehicle
    return true

func link_machine_gun(sprung: Node3D, vehicle: Node3D) -> bool:
    mg_shield = yaw.get_node_or_null("vehicle#bone_mg_aa_h_4") as Node3D
    mg_weapon = yaw.get_node_or_null("vehicle#bone_mg_aa_v_5") as Node3D
    mg_mount = sprung.get_node_or_null("Turret") as Node3D
    mg_gun = sprung.get_node_or_null("Turret/Gun") as Node3D
    mg_muzzle = sprung.get_node_or_null("Turret/Gun/Muzzle") as Marker3D
    mg_alt_muzzle = sprung.get_node_or_null("Turret/Muzzle") as Marker3D
    mg_eject = sprung.get_node_or_null("Turret/Gun/Eject") as Marker3D
    for node in [mg_mount, mg_gun, mg_shield, mg_weapon, mg_muzzle, mg_alt_muzzle, mg_eject]:
        if not is_instance_valid(node):
            return false

    for node in [mg_mount, mg_muzzle, mg_alt_muzzle, mg_eject]:
        mg_originals[node] = node.transform

    # Native gun forward is -Z. Keep both native muzzle references working,
    # including the one outside the pitch/recoil node.
    var hinge := Transform3D(Basis(Vector3.UP, PI), MG_HINGE)
    mg_gun_rest = mg_gun.position
    if vehicle.get("_mg_barrel") == mg_gun:
        mg_gun_rest.z = vehicle.get("_mg_barrel_rest_z")
    mg_weapon_bind = hinge.affine_inverse() * mg_weapon.transform
    mg_shield_bind = hinge.affine_inverse() * mg_shield.transform
    mg_shield_bind.origin += mg_gun_rest
    mg_muzzle.position = hinge.affine_inverse() * MG_TIP
    mg_eject.position = Vector3(-0.05, mg_muzzle.position.y, 0.12)
    process_priority = 1
    _update_machine_gun()
    return true

func _sync_native_gun() -> bool:
    if native_lay == null:
        return false
    if not is_instance_valid(native_host) or native_host.get("dead"):
        return false
    if (not is_instance_valid(native_mount) or not is_instance_valid(native_tip)
            or native_host.get("gun_lay") != native_lay or native_host.get("_turret") != native_mount
            or native_host.get("_muzzle") != native_tip):
        _unlink_native_gun()
        return false
    native_mount.transform = yaw.transform * Transform3D(Basis(Vector3.UP, PI), Vector3.ZERO)
    native_host.set("_turret_yaw", native_mount.rotation.y)
    native_lay.set("elev", -pitch.rotation.x)
    native_lay.get("gun").rotation.x = -pitch.rotation.x
    native_tip.global_position = muzzle.global_position
    return true

func _process(_delta: float) -> void:
    _sync_native_gun()
    if not mg_originals.is_empty() and is_instance_valid(mg_gun):
        _update_machine_gun()

func _update_machine_gun() -> void:
    # The station rides on the main turret. Defilade still controls its
    # independent bearing, pitch, barrel kick, firing effects and belt.
    mg_mount.global_position = yaw.to_global(MG_HINGE) - mg_mount.global_basis * mg_gun_rest
    mg_shield.global_transform = mg_mount.global_transform * mg_shield_bind
    mg_weapon.global_transform = mg_gun.global_transform * mg_weapon_bind
    mg_alt_muzzle.transform = mg_gun.transform * mg_muzzle.transform

func _exit_tree() -> void:
    _unlink_native_gun()
    if is_instance_valid(coax_vehicle):
        if coax_vehicle.get("_coax_muzzle") == coax_muzzle:
            coax_vehicle.set("_coax_muzzle", null)
            
    for node in mg_originals:
        if is_instance_valid(node):
            if node == mg_mount:
                mg_mount.position = mg_originals[node].origin
            else:
                node.transform = mg_originals[node]
    mg_originals.clear()

func _animate_barrel() -> void:
    var tween = create_tween()

    tween.tween_property(
        recoil, "position:z", -0.450, 0.08
    )

    tween.tween_property(
        recoil, "position:z", -0.390, 0.08
    )

    tween.tween_property(
        recoil, "position:z", 0.0, 0.44
    )

func _animate_lower_flap() -> void:
    var tween = create_tween()

    firing_cycle = tween

    tween.tween_interval(0.09)

    tween.tween_property(
        lower, "rotation_degrees:x", -30.0, 0.13
    )

    tween.tween_interval(0.48)

    tween.tween_property(
        lower, "rotation_degrees:x", 0.0, 0.25
    )

func _animate_upper_flap() -> void:
    var tween = create_tween()

    tween.tween_interval(0.30)

    tween.tween_property(
        upper, "rotation_degrees:x", 45.0, 0.03
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 67.0, 0.04
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 76.0, 0.04
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 80.0, 0.05
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 0.0, 0.16
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 13.0, 0.06
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 0.0, 0.07
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 4.0, 0.04
    )

    tween.tween_property(
        upper, "rotation_degrees:x", 0.0, 0.05
    )

func play_firing_animation() -> void:
    _animate_barrel()
    _animate_lower_flap()
    _animate_upper_flap()

func play_shot_feedback() -> void:
    var origin = muzzle.global_position

    var direction = muzzle.global_basis.z.normalized()

    var heading = -yaw.rotation.y

    shot_feedback.emit(
        origin,
        direction,
        heading
    )

    play_firing_animation()

func is_busy() -> bool:
    if firing_cycle != null and firing_cycle.is_running():
        return true
    
    return false

func track_target(
    world_position: Vector3,
    delta: float
) -> void:
    elevation_reachable = false

    if not is_instance_valid(yaw):
        return

    if not world_position.is_finite():
        return

    var parent := yaw.get_parent_node_3d()

    if not is_instance_valid(parent):
        return

    var local_target := parent.to_local(world_position)

    var direction := local_target - yaw.position

    direction.y = 0.0

    if direction.length_squared() < 0.0001:
        return

    var desired_yaw := atan2(
        direction.x,
        direction.z
    )

    var speed := deg_to_rad(spec[&"traverse_deg_s"])

    yaw.rotation.y = rotate_toward(
        yaw.rotation.y,
        desired_yaw,
        speed * delta
    )

    _track_elevation(world_position, delta)

func return_home(delta: float) -> void:
    if not is_instance_valid(yaw):
        return

    yaw.rotation.y = rotate_toward(
        yaw.rotation.y,
        0.0,
        deg_to_rad(spec[&"traverse_deg_s"]) * delta
    )

    if is_instance_valid(pitch):
        pitch.rotation.x = move_toward(
            pitch.rotation.x,
            0.0,
            deg_to_rad(spec[&"elevation_deg_s"]) * delta
        )

# Solve at the final yaw so acquisition and tracking agree even mid-traverse.
func _required_elevation(point: Vector3, bore_height: float) -> float:
    var local := yaw.get_parent_node_3d().to_local(point) - yaw.position
    var run := Vector2(local.x, local.z).length() - pitch.position.z
    if run <= 0.001:
        return INF
    var rise := local.y - pitch.position.y
    var offset := clampf(bore_height / Vector2(run, rise).length(), -1.0, 1.0)
    return atan2(rise, run) - asin(offset)

func _within_limits(angle: float) -> bool:
    return (angle >= deg_to_rad(spec[&"min_elevation_deg"])
        and angle <= deg_to_rad(spec[&"max_elevation_deg"]))

func can_elevate(point: Vector3, tip: Marker3D) -> bool:
    return (is_instance_valid(yaw) and is_instance_valid(pitch) and is_instance_valid(tip)
        and _within_limits(_required_elevation(point, tip.position.y)))

func _track_elevation(world_position: Vector3, delta: float) -> void:
    elevation_reachable = false
    if not is_instance_valid(pitch) or not is_instance_valid(muzzle):
        return

    var elevation := _required_elevation(world_position, muzzle.position.y)
    if not is_finite(elevation):
        return

    elevation_reachable = _within_limits(elevation)
    var limited := clampf(elevation, deg_to_rad(spec[&"min_elevation_deg"]),
        deg_to_rad(spec[&"max_elevation_deg"]))
    var step := deg_to_rad(spec[&"elevation_deg_s"]) * delta
    var current := -pitch.rotation.x
    # GunLay controls the motion. Keep the M1128 pivot correction if the
    # native gun stalls, diverges, or asks for an unreachable elevation.
    var goal := limited
    if _sync_native_gun() and elevation_reachable:
        native_lay.call("lay", delta, world_position)
        var proposed: float = native_lay.get("elev")
        var remaining := absf(proposed - limited)
        if _within_limits(proposed) and (remaining <= deg_to_rad(0.15) or remaining < absf(current - limited)):
            goal = proposed
    pitch.rotation.x = -move_toward(current, goal, step)
    _sync_native_gun()

func is_aligned(world_position: Vector3) -> bool:
    if not is_instance_valid(muzzle):
        return false

    if not elevation_reachable:
        return false

    if not world_position.is_finite():
        return false

    var direction := (
        world_position - muzzle.global_position
    )

    if direction.length_squared() < 0.0001:
        return false

    var desired := direction.normalized()

    var actual := muzzle.global_basis.z.normalized()

    var error := actual.angle_to(desired)

    return error <= deg_to_rad(spec[&"alignment_deg"])
