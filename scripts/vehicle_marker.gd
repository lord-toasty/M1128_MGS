extends RefCounted

# Replace only the Stryker pixels on native marks and roster items. Defilade
# still draws the plate, pips, labels and hover, and owns all hit testing.
const FIGURE := &"f0|stryker|19"
const INK := """
shader_type canvas_item;
uniform sampler2D profile : source_color, filter_linear, repeat_disable;
uniform bool premul = false;
uniform vec2 sheet_size;
uniform vec4 cell;
varying vec4 native_ink;
void vertex() {
    native_ink = COLOR;
}
void fragment() {
    vec2 size = vec2(textureSize(TEXTURE, 0));
    vec2 pos = UV * size;
    bool sheet = all(lessThan(abs(size - sheet_size), vec2(0.5)));
    bool inside = all(greaterThanEqual(pos, cell.xy)) && all(lessThan(pos, cell.xy + cell.zw));
    bool single = all(equal(size, vec2(192.0, 85.0)));
    if ((sheet && inside) || single) {
        vec2 at = single ? UV : (pos - cell.xy) / cell.zw;
        // The mask supplies coverage. Keep the HUD fade, apply it once.
        float a = native_ink.a * texture(profile, at).a;
        COLOR = vec4(vec3(premul ? a : 1.0), a);
    }
}
"""

var art: Texture2D
var _material: ShaderMaterial
var _roster_material: ShaderMaterial
var _roster_ids := {}
var _tracked := {}
var _bound := {}
var _source_id := 0
var _scale := -1.0

func track(vehicle: Node3D) -> void:
    _tracked[vehicle.get_instance_id()] = weakref(vehicle)

func _unbind(id: int) -> void:
    if not _bound.has(id):
        return
    var mark = _bound[id].node.get_ref()
    if is_instance_valid(mark) and mark.get_material() == _bound[id].material:
        mark.set_material(null)
        mark.use_parent_material = _bound[id].inherited
    _bound.erase(id)

func restore() -> void:
    for id in _bound.keys():
        _unbind(id)
    _roster_ids.clear()
    _roster_material = null
    _tracked.clear()
    _material = null
    _source_id = 0

func _read_cell(vp) -> bool:
    if not is_instance_valid(vp) or not vp is SubViewport or vp.get_child_count() == 0:
        return false
    var cells = vp.get_child(0).get("cells")
    if not cells is Dictionary or not cells.get(FIGURE) is Rect2:
        return false
    var box: Rect2 = cells[FIGURE]
    if not box.has_area() or not Rect2(Vector2.ZERO, Vector2(vp.size)).encloses(box):
        return false
    _material.set_shader_parameter("sheet_size", Vector2(vp.size))
    _material.set_shader_parameter("cell", Vector4(box.position.x, box.position.y, box.size.x, box.size.y))
    return true

func _layout(marks) -> void:
    var scale = marks.get("_baked_for")
    if (not scale is float or scale <= 0.0) and marks.has_method("_device_px"):
        scale = marks.call("_device_px")
    if not scale is float or scale <= 0.0:
        return
    if _source_id == marks.get_instance_id() and is_equal_approx(scale, _scale):
        return
    _source_id = marks.get_instance_id()
    _scale = scale
    _material.set_shader_parameter("sheet_size", Vector2.ZERO)
    if _read_cell(marks.get("_vp")):
        return
    # The game's temporary painter lives for only a few frames. Ask a
    # detached copy for the current layout once per UI scale. Never rebake
    # the live sheet or call take_over_path on the shared texture.
    if marks.has_method("_bake") and marks.get_script() != null:
        var layout = marks.get_script().new()
        layout.call("_bake", scale)
        _read_cell(layout.get("_vp"))
        layout.free()

func _matches(mark, hull) -> bool:
    if not is_instance_valid(mark) or not mark is Node2D:
        return false
    var entry = mark.get("e")
    return entry is Dictionary and entry.get("hull") == hull

func _make_material(layer) -> ShaderMaterial:
    var shader := Shader.new()
    var modes := PackedStringArray()
    var parent = layer.get_material() if is_instance_valid(layer) and layer is CanvasItem else null
    if parent is CanvasItemMaterial:
        if parent.blend_mode == CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA:
            modes.append("blend_premul_alpha")
        if parent.light_mode == CanvasItemMaterial.LIGHT_MODE_UNSHADED:
            modes.append("unshaded")
    shader.code = INK if modes.is_empty() else INK.replace("shader_type canvas_item;",
        "shader_type canvas_item;\nrender_mode " + ", ".join(modes) + ";")
    var result := ShaderMaterial.new()
    result.shader = shader
    result.set_shader_parameter("profile", art)
    result.set_shader_parameter("premul", modes.has("blend_premul_alpha"))
    return result

func _attach(id: int, node: CanvasItem, mat: ShaderMaterial) -> void:
    if is_instance_valid(node.get_material()):
        return
    _bound[id] = {"node": weakref(node), "inherited": node.use_parent_material, "material": mat}
    node.use_parent_material = false
    node.set_material(mat)

func _is_ours(v) -> bool:
    return v is Node3D and is_instance_valid(v) and _tracked.has(v.get_instance_id()) \
        and not v.get("dead") and v.has_node("M1128Runtime")

func _roster_mgs(item: Control) -> bool:
    # A folded item may stand for several units. Don't label a mixed stack MGS.
    var e = item.get("e")
    var hull = e.get("hull") if e is Dictionary else null
    var units = item.get("units")
    if units is Array and not units.is_empty():
        for member in units:
            var vehicle = member.get("hull") if member is Dictionary else member
            if not _is_ours(vehicle):
                return false
        return hull == null or _is_ours(hull)
    return _is_ours(hull)

func _update_roster(command) -> void:
    var roster = command.get("_unit_roster")
    var items = roster.get("_items") if is_instance_valid(roster) else null
    var current := {}
    if items is Array:
        for item in items:
            if not is_instance_valid(item) or not item is Control or not _roster_mgs(item):
                continue
            if _roster_material == null:
                _roster_material = _make_material(roster.get("_root"))
            if current.is_empty():
                for key in ["cell", "sheet_size"]:
                    var value = _material.get_shader_parameter(key)
                    if value != null and _roster_material.get_shader_parameter(key) != value:
                        _roster_material.set_shader_parameter(key, value)
            var id = item.get_instance_id()
            current[id] = true
            _attach(id, item, _roster_material)
    # UnitRoster reuses controls after deaths, sorting, folding and selection.
    for id in _roster_ids:
        if not current.has(id):
            _unbind(id)
    _roster_ids = current

func update(api) -> void:
    if _tracked.is_empty() or art == null:
        return
    if not api.is_in_match() or api.is_online_mp() or api.is_solo_split_active():
        restore()
        return
    var game = api.get_game()
    var command = game.get("command") if is_instance_valid(game) else null
    var marks = command.get("_unit_marks") if is_instance_valid(command) else null
    var nodes = marks.get("_nodes") if is_instance_valid(marks) and marks is CanvasLayer else null
    if not nodes is Dictionary:
        for id in _bound.keys():
            _unbind(id)
        return
    if _material == null:
        _material = _make_material(marks.get("_root"))
    _layout(marks)
    _update_roster(command)
    var by_hull = null
    for id in _tracked.keys():
        var hull = _tracked[id].get_ref()
        if not is_instance_valid(hull) or hull.get("dead") or not hull.has_node("M1128Runtime"):
            _unbind(id)
            _tracked.erase(id)
            continue
        var mark = nodes.get(id)
        if not _matches(mark, hull):
            # Some HUD versions key markers by a group instead of hull ID.
            if by_hull == null:
                by_hull = {}
                for candidate in nodes.values():
                    if not is_instance_valid(candidate) or not candidate is Node2D:
                        continue
                    var entry = candidate.get("e")
                    if entry is Dictionary and is_instance_valid(entry.get("hull")):
                        by_hull[entry.hull.get_instance_id()] = candidate
            mark = by_hull.get(id)
        if not is_instance_valid(mark):
            _unbind(id)
            continue
        if _bound.has(id) and _bound[id].node.get_ref() != mark:
            _unbind(id)
        var shown = mark.get("show_e")
        var crowd = mark.get("crowd")
        if (shown is Dictionary and not shown.is_empty() and shown.get("hull") != hull) or (crowd is Array and crowd.size() > 1):
            _unbind(id)
            continue
        _attach(id, mark, _material)
