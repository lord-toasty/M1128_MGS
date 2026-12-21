extends Node

signal fire_requested(direction: Vector3)

enum Shot { HULL, INFANTRY, COAX }

var spec: Dictionary

var vehicle: Node3D
var turret
var api

var target: Node3D
var hull_aim_height: float

var acquisition_timer := 0.0
var idle_timer := 0.0

var ammunition
var aim_timer := 0.0

var auto_fire_enabled := true

var gunnery: Script

var coax: Dictionary
var infantry_range: float

var infantry: Node3D

var burst_left := 0
var coax_wait := 0.0

func setup(
    vehicle_node: Node3D,
    turret_controller,
    ammunition_controller,
    mod_api,
    weapon_spec: Dictionary
) -> void:
    spec = weapon_spec
    vehicle = vehicle_node
    turret = turret_controller
    ammunition = ammunition_controller
    api = mod_api

    coax = vehicle.get_script().get_script_constant_map()
    infantry_range = spec[&"infantry_range"]
    if spec.get(&"coax", false):
        infantry_range = maxf(infantry_range, spec[&"coax_range"])

    var helper = coax.get("HULL_GUNNERY")

    if helper is Script and helper.has_method("friend_in_line"):
        gunnery = helper
    else:
        gunnery = null
        api.log_warn("Friendly-fire checker unavailable.")

func _acquire_target() -> void:
    var sight = vehicle.call("sight_point")

    var candidate = vehicle.call(
        "_ifv_pick_hull",
        sight,
        spec[&"max_range"],
        spec[&"min_range"]
    )

    if not is_instance_valid(candidate):
        return

    if candidate.get("dead"):
        return

    if candidate.get("team") == vehicle.get("team"):
        return

    target = candidate
    hull_aim_height = spec[&"aim_height"]
    # Native aim_height is static and takes the target vehicle.
    var script: Script = vehicle.get_script()
    if script.has_method("aim_height"):
        var height = script.call("aim_height", target)
        if height is float and is_finite(height) and height > 0.0:
            hull_aim_height = height

func _validate_target() -> bool:
    if not is_instance_valid(target):
        return false

    if target.get("dead"):
        return false

    if target.get("team") == vehicle.get("team"):
        return false

    var sight = vehicle.call("sight_point")

    return vehicle.call(
        "_ifv_hull_ok",
        target,
        sight,
        spec[&"max_range"],
        spec[&"min_range"]
    )

func _process(delta: float) -> void:
    if not is_instance_valid(vehicle):
        return

    if not is_instance_valid(turret):
        return

    if not api.is_in_match() or api.is_online_mp():
        return

    if get_tree().paused:
        return

    if vehicle.get("dead"):
        return

    var was_ready: bool = ammunition.can_fire()

    var engaged := (
        is_instance_valid(target)
        or is_instance_valid(infantry)
    )

    ammunition.advance(
        delta,
        auto_fire_enabled and engaged
    )

    coax_wait = maxf(0.0, coax_wait - delta)

    if not was_ready or not auto_fire_enabled:
        aim_timer = 0.0

    if turret.is_busy():
        return

    acquisition_timer -= delta

    if acquisition_timer <= 0.0:
        acquisition_timer = spec[&"scan_s"]
        _scan_targets()

    # Vehicle engagement
    if is_instance_valid(target) and not target.get("dead"):
        idle_timer = 0.0

        var point := _hull_point()

        turret.track_target(point, delta)

        if was_ready:
            _aim_cannon(point, delta, Shot.HULL)

    # Infantry engagement
    elif is_instance_valid(infantry) and not infantry.get("dead"):
        idle_timer = 0.0

        _track_infantry(delta, was_ready)

    # No available targets
    else:
        aim_timer = 0.0
        idle_timer += delta

        if idle_timer >= spec[&"return_home_s"]:
            turret.return_home(delta)

func _scan_targets() -> void:
    # Retain a valid vehicle target.
    if _validate_target():
        return

    target = null

    # Vehicles receive targeting priority.
    _acquire_target()

    if is_instance_valid(target):
        infantry = null
        aim_timer = 0.0
        return

    # Retain a valid infantry target.
    if _valid_soldier(infantry):
        return

    infantry = null
    aim_timer = 0.0

    # Native infantry acquisition.
    var picked := vehicle.call(
        "_pick_target",
        infantry_range
    ) as Node3D

    # Find another soldier if the native target
    # is outside our mechanical limits.
    if not _valid_soldier(picked):
        picked = null

        var nearest := INF

        for other in api.get_soldiers():
            if not is_instance_valid(other):
                continue

            var distance: float = (
                vehicle.global_position.distance_squared_to(
                    other.global_position
                )
            )

            if distance >= nearest:
                continue

            if not _valid_soldier(other, true):
                continue

            nearest = distance
            picked = other

    if is_instance_valid(picked):
        infantry = picked

func _usable_point(point: Variant, who: Node3D, radius: float) -> bool:
    # Some native calls return zero when the host lacks a gun solution.
    return (point is Vector3 and point.is_finite() and not point.is_zero_approx()
        and point.distance_squared_to(who.global_position) <= radius * radius)

func _hull_point() -> Vector3:
    if vehicle.has_method("_hull_aim_at"):
        var point = vehicle.call("_hull_aim_at", vehicle.call("sight_point"), target)
        if _usable_point(point, target, 8.0):

            return point

    return target.global_position + Vector3.UP * hull_aim_height

func _soldier_point(who: Node3D) -> Vector3:
    if gunnery != null and gunnery.has_method("aim"):
        var point = gunnery.call("aim", vehicle, turret.muzzle.global_position, who)
        if _usable_point(point, who, 3.0):

            return point

    return who.global_position + Vector3.UP

func _valid_soldier(
    who: Node3D,
    known_soldier := false,
    point := Vector3.INF
) -> bool:

    if not is_instance_valid(who):
        return false

    if not known_soldier and not api.get_soldiers().has(who):
        return false

    if who.get("dead") or api.get_prop(who, "hp", 1.0) <= 0.0:
        return false

    if who.get("team") == vehicle.get("team"):
        return false

    var sight: Vector3 = vehicle.call("sight_point")

    if not vehicle.call("_can_see", sight, who):
        return false
    # Reuse the tracked solution during the final visibility check.
    if not point.is_finite():
        point = _soldier_point(who)

    # At least one weapon must be able to engage.
    return _cannon_reaches(point) or _coax_reaches(point)

func _cannon_reaches(point: Vector3) -> bool:
    var sight: Vector3 = vehicle.call("sight_point")
    var distance := sight.distance_to(point)
    return (distance >= spec[&"min_range"] and distance <= spec[&"infantry_range"]
        and turret.can_elevate(point, turret.muzzle))

func _coax_reaches(point: Vector3) -> bool:
    var tip := turret.coax_muzzle as Marker3D
    if not spec.get(&"coax", false) or not is_instance_valid(tip) or vehicle.get("_coax_muzzle") != tip:
        return false
    var distance := tip.global_position.distance_to(point)
    return (distance >= spec[&"coax_min_range"] and distance <= spec[&"coax_range"]
        and turret.can_elevate(point, tip))

# The two weapons share a target, but have different muzzle visibility
# and friendly-fire rules. Check the actual weapon just before firing.
func _clear_infantry_shot(origin: Vector3, point: Vector3, shot: Shot) -> bool:
    if not _valid_soldier(infantry, false, point):
        return false

    if shot == Shot.COAX:
        # Only ask once aligned. A target outside the current firing arc
        # must still be selectable so the custom rig can turn toward it.
        if vehicle.has_method("_coax_man_in_envelope"):
            var eligible = vehicle.call("_coax_man_in_envelope", infantry)

            if eligible != true:
                return false
        return vehicle.call("_can_see", origin, infantry)

    if gunnery.has_method("sees"):
        var visible = gunnery.call("sees", vehicle, origin, infantry)

        if visible != true:
            return false
    elif not vehicle.call("_can_see", origin, infantry):
        return false

    if gunnery.has_method("near_friend_of"):
        var nearby = gunnery.call("near_friend_of", vehicle, origin, infantry)

        if nearby != false:
            return false
    return true

func _clear_shot(origin: Vector3, point: Vector3, shot: Shot) -> bool:
    if gunnery == null:
        return false
    if shot != Shot.HULL:
        if not _clear_infantry_shot(origin, point, shot):
            return false
    elif not _validate_target() or not vehicle.call("sees_hull", origin, target):
        return false
    return gunnery.call("friend_in_line", vehicle, origin, point) == false

func _aim_cannon(
    point: Vector3,
    delta: float,
    shot: Shot
) -> void:

    if not auto_fire_enabled or not ammunition.can_fire() or not turret.is_aligned(point):
        aim_timer = 0.0
        return

    aim_timer += delta

    if aim_timer < spec[&"aim_s"]:
        return

    aim_timer = 0.0

    var origin: Vector3 = turret.muzzle.global_position

    if not _clear_shot(origin, point, shot):
        return

    var bore: Vector3 = turret.muzzle.global_basis.z.normalized()
    var direction := _hull_direction(origin, bore) if shot == Shot.HULL else bore
    if shot == Shot.HULL:
        # Recheck the actual projectile path, including any native lead.
        var endpoint := origin + direction * origin.distance_to(point)
        if gunnery.call("friend_in_line", vehicle, origin, endpoint) != false:
            return
    fire_requested.emit(direction)

func _hull_direction(origin: Vector3, bore: Vector3) -> Vector3:
    if not vehicle.has_method("_hull_fire_dir"):
        return bore
    var direction = vehicle.call("_hull_fire_dir", origin, target)
    if not direction is Vector3 or not direction.is_finite() or direction.is_zero_approx():

        return bore

    var error := rad_to_deg(bore.angle_to(direction))
    # Alignment gates the physical barrel before the shot. Allow the native
    # solution a separate bounded correction; never relax turret alignment.
    var limit := float(spec[&"alignment_deg"])
    var tolerance = coax.get("LAY_TOLERANCE")
    if tolerance is float and is_finite(tolerance) and tolerance > 0.0:
        limit = clampf(rad_to_deg(tolerance), limit, maxf(limit, spec[&"lead_limit_deg"]))
    if error > limit:
        return bore

    return direction.normalized()

func _track_infantry(
    delta: float,
    was_ready: bool
) -> void:

    var point := _soldier_point(infantry)

    var tip := turret.coax_muzzle as Marker3D

    # Determine which weapons can engage.
    var use_cannon := was_ready and _cannon_reaches(point)

    var use_coax := _coax_reaches(point)

    var aim := point

    # Prioritize coaxial alignment while the
    # main cannon is unavailable.
    if not use_cannon:
        aim_timer = 0.0

        if use_coax:
            var offset: Vector3 = (
                tip.global_position
                - turret.muzzle.global_position
            )

            aim -= offset.slide(
                -tip.global_basis.z.normalized()
            )

    # Move the turret.
    turret.track_target(aim, delta)

    # Main cannon engagement.
    if use_cannon:
        _aim_cannon(point, delta, Shot.INFANTRY)

    # Coaxial engagement.
    if not use_coax:
        return

    if not auto_fire_enabled:
        return

    if turret.is_busy() or coax_wait > 0.0:
        return

    var origin := tip.global_position

    var direction := point - origin

    var forward := -tip.global_basis.z.normalized()

    # Check coaxial alignment.
    if forward.angle_to(direction) > deg_to_rad(spec[&"coax_alignment_deg"]):
        return

    # Check ammunition availability.
    var belt := int(vehicle.get("_mg_belt"))

    if belt <= 0:
        return

    if vehicle.get("_mg_reload") > 0.0:
        return

    # Check visibility and friendly fire.
    if not _clear_shot(origin, point, Shot.COAX):
        return

    # Ask the native stock before firing the first round of a burst.
    if burst_left <= 0:
        var size := randi_range(spec[&"coax_burst"].min(), spec[&"coax_burst"].max())
        if ammunition.stock.has_method("burst"):
            size = ammunition.stock.call("burst", size)
        if size <= 0:
            coax_wait = spec[&"coax_interval_s"]
            return
        burst_left = size

    # The soldier overload resolves the shot itself and returns void.
    if vehicle.has_method("_shoot_mg"):
        vehicle.call("_shoot_mg", origin, infantry, coax.MG_SMOKE_EVERY)

    else:

        vehicle.call("_shoot_mg_at", origin, point, coax.MG_SMOKE_EVERY, spec[&"coax_range"])

    # Deduct ammunition if the native helper hasn't.
    if vehicle.get("_mg_belt") == belt:
        vehicle.set("_mg_belt", belt - 1)

    burst_left -= 1
    coax_wait = spec[&"coax_interval_s"]
    if burst_left == 0:
        var gap := randf_range(spec[&"coax_gap_s"].min(), spec[&"coax_gap_s"].max())
        if ammunition.stock.has_method("gap"):
            gap = ammunition.stock.call("gap", gap)
        coax_wait = maxf(coax_wait, gap)
