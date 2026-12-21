extends "res://scripts/vehicles/troop_bay.gd"

# MSG_Rigging.blend deck samples converted from Blender (x, y, z) to
# hull-local Godot (x, z, -y). The hull already carries the 180-degree turn.
const DECK_POINTS := [
    Vector3(-1.18, 2.0952, -3.10), Vector3(1.18, 2.0885, -3.10),
    Vector3(-0.50, 2.0952, -3.58), Vector3(0.50, 2.0885, -3.58)
]

# Native TroopBay plans use fractions of the carrier dimensions. Rotate
# hull-local X/Z by 180 degrees into the M1130's vehicle-local frame.
const STOCK_SIZE := Vector3(3.14, 2.62, 7.29)
# Side riders face over the flanks. Splay the rear pair 18 degrees each
# so the seated animation's inside boots separate as the legs extend.
const FACING := [
    Vector3.RIGHT, Vector3.LEFT,
    Vector3(0.309017, 0, 0.951057), Vector3(-0.309017, 0, 0.951057)
]
var seat_limit := DECK_POINTS.size()
var rider_hull: Node3D
var _deck_plan: Array = []

func plan() -> Array:
    if _deck_plan.is_empty():
        for i in top_capacity():
            var at: Vector3 = DECK_POINTS[i] * Vector3(-1, 1, -1)
            at.y += 0.0103
            _deck_plan.append({"at": at / STOCK_SIZE, "kneel": false, "face": FACING[i]})
    return _deck_plan

func inside_capacity() -> int:
    return 0

func top_capacity() -> int:
    return clampi(seat_limit, 0, DECK_POINTS.size())

func _top_slots() -> Array:
    if not is_instance_valid(rider_hull) or not rider_hull.is_inside_tree():
        return super._top_slots()
    var seats := []
    for i in top_capacity():
        seats.append(rider_hull.to_global(DECK_POINTS[i]))
    return seats

# Route ordinary transport orders through Defilade's exterior boarding path.
# TroopBay still owns eligibility, claims, climbing, release and casualty logic.
func order_aboard(s: Soldier, direct := false, yields := false, _on_top_asked := false) -> bool:
    return super.order_aboard(s, direct, yields, true)
