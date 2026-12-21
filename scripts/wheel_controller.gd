extends Node

var vehicle: Node3D
var rig: Node3D

var rolling_pivots: Array = []
var previous_positions: Dictionary = {}

var wheel_radius: float = 0.5995

const MAX_STEERING := 25.0
const STEERING_SPEED := 4.0

func setup(vehicle_node: Node3D, rig_node: Node3D, rolling: Array, radius: float) -> void:

    vehicle = vehicle_node
    rig = rig_node
    rolling_pivots = rolling
    wheel_radius = radius

    for pivot in rolling_pivots:
        previous_positions[pivot] = _wheel_position(pivot)

func _wheel_position(pivot: Node3D) -> Vector3:
    return pivot.global_position

func _process(delta: float) -> void:
    if not is_instance_valid(vehicle):
        return
    
    if not is_instance_valid(rig):
        return
    
    for pivot in rolling_pivots:
        if not is_instance_valid(pivot):
            continue
        
        _update_wheel(pivot, delta)

func _update_wheel(pivot: Node3D, delta: float) -> void:

    var current = _wheel_position(pivot)
    var previous: Vector3 = previous_positions[pivot]

    var displacement = current - previous

    previous_positions[pivot] = current

    if displacement.length_squared() < 0.00000001:
        return
    
    var basis = rig.global_transform.basis.orthonormalized()
    
    var local_motion = basis.inverse() * displacement

    var rotation_amount = local_motion.z / wheel_radius

    pivot.rotate_x(rotation_amount)

    var parent = pivot.get_parent()

    if parent.name.begins_with("Steer_"):
        _update_steering(parent, local_motion, delta)

func _update_steering(pivot: Node3D, motion: Vector3, delta: float) -> void:
    
    if absf(motion.z) < 0.0001:
        return
    
    var direction = signf(motion.z)

    var target_angle = atan2(motion.x * direction, absf(motion.z))

    var limit = deg_to_rad(MAX_STEERING)

    target_angle = clampf(target_angle, -limit, limit)

    pivot.rotation.y = move_toward(pivot.rotation.y, target_angle, STEERING_SPEED * delta)
