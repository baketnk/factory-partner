"""Fixed map RPC and offline SVG rendering (no game or browser assets)."""

import xml.etree.ElementTree as ET

ENTITY_LAYERS = ("natural", "resources", "buildings", "threats")
RESOURCE_COLORS = {
    "iron-ore": "#aadfff", "copper-ore": "#ff995e", "coal": "#171820",
    "stone": "#e5dbc0", "crude-oil": "#bf82de", "uranium-ore": "#bfff60",
}


def observe(game, *, radius=1, x=None, y=None):
    if type(radius) is not int or not 0 <= radius <= 2:
        raise ValueError("map radius must be an integer from 0 to 2 chunks")
    params = {"radius": radius}
    if x is not None or y is not None:
        if not all(type(n) in (int, float) and abs(n) <= 1_000_000 for n in (x, y)):
            raise ValueError("map center requires two finite tile coordinates within ±1000000")
        params.update(x=x, y=y)
    result = game.call("map", **params)
    # Factorio can encode empty Lua sequences as objects; keep the JSON schema stable.
    if not result["chunks"]:
        result["chunks"] = []
    for chunk in result["chunks"]:
        for layer in ENTITY_LAYERS:
            if not chunk[layer]:
                chunk[layer] = []
    return result


def _terrain(name):
    if "water" in name or "ocean" in name:
        return "#183f63" if "deep" in name else "#296c9b"
    if "lava" in name:
        return "#9d471e"
    if "ice" in name or "snow" in name:
        return "#638699"
    if name in ("out-of-map", "empty-space"):
        return "#202333"
    if "grass" in name:
        return "#3c573c"
    if "sand" in name or "dirt" in name:
        return "#675842"
    return "#4b5354"


def _element(parent, tag, **attrs):
    return ET.SubElement(parent, tag, {k.replace("_", "-"): str(v) for k, v in attrs.items()})


def _rect(parent, x, y, w, h, color, **attrs):
    return _element(parent, "rect", x=x, y=y, width=w, height=h, fill=color, **attrs)


def _chunk(parent, chunk, data):
    step, size = data["terrain_step"], data["chunk_size"]
    x, y = chunk["cx"] * size, chunk["cy"] * size
    # Clip symbols at the chunk edge so uncharted chunks stay blank.
    panel = _element(parent, "svg", x=x, y=y, width=size, height=size, overflow="hidden")
    visibility = "visible" if chunk["visible"] else "fogged"
    limited = ", ".join(layer for layer, hit in chunk["limited"].items() if hit)
    _element(panel, "title").text = (
        f"Chunk ({chunk['cx']}, {chunk['cy']}), {visibility}; pollution {chunk['pollution']:.2f}"
        + (f"; limited: {limited}" if limited else "")
    )
    for i, name in enumerate(chunk["terrain"]):
        row, col = divmod(i, size // step)
        _rect(panel, col * step, row * step, step, step, _terrain(name))
    pollution = chunk["pollution"]
    if pollution > 0:
        _rect(panel, 0, 0, size, size, "#fd503f",
              opacity=f"{min(0.75, 0.12 + pollution / 400):.3f}")
    for e in chunk["natural"]:
        color = "#83b561" if e["type"] == "tree" else "#c9b89b"
        _element(panel, "circle", cx=e["x"] - x, cy=e["y"] - y, r=0.6, fill=color)
    half = data["resource_step"] / 2
    for e in chunk["resources"]:
        dot = _element(panel, "circle", cx=e["x"] - x + half, cy=e["y"] - y + half,
                       r=1.25, fill=RESOURCE_COLORS.get(e["name"], "#ece470"), stroke="#1e262b", stroke_width=0.25)
        _element(dot, "title").text = f"{e['name']}: {e['amount']} across {e['count']} entities"
    for layer in ("buildings", "threats"):
        for e in chunk[layer]:
            if layer == "threats":
                dot = _element(panel, "circle", cx=e["x"] - x, cy=e["y"] - y, r=1.65,
                               fill="#ff54b7", stroke="#3e1236", stroke_width=0.3)
            else:
                color = "#ffba58" if e["type"] in ("transport-belt", "underground-belt", "splitter") else "#f1f4f6"
                dot = _rect(panel, e["x"] - x - 0.65, e["y"] - y - 0.65, 1.3, 1.3, color)
            _element(dot, "title").text = e["name"]
    border = {"stroke_dasharray": "1 1"} if not chunk["visible"] else {}
    _rect(panel, 0.15, 0.15, size - 0.3, size - 0.3, "none",
          stroke="#a3b1b7", stroke_width=0.3, **border)


def render_svg(data):
    """Render the JSON snapshot without asking the game for anything else."""
    b = data["bounds"]
    size = data["chunk_size"]
    scale = 4
    map_w = (b["right"] - b["left"]) * size * scale
    map_h = (b["bottom"] - b["top"]) * size * scale
    width = max(map_w, 460)
    origin_x = (width - map_w) // 2
    root = ET.Element("svg", xmlns="http://www.w3.org/2000/svg", viewBox=f"0 0 {width} {map_h + 64}")
    caption = f"{data['surface']} · tick {data['tick']} · charted map"
    _element(root, "title").text = caption
    _rect(root, 0, 0, width, map_h + 64, "#141a22")
    _rect(root, origin_x, 0, map_w, map_h, "#090d14")
    world = _element(root, "g", transform=(
        f"translate({origin_x} 0) scale({scale}) translate({-b['left'] * size} {-b['top'] * size})"
    ))
    for chunk in data["chunks"]:
        _chunk(world, chunk, data)
    text = _element(root, "g", fill="#e8eef0", font_family="sans-serif", font_size=12)
    _element(text, "text", x=10, y=map_h + 17).text = caption
    legend = (("Water", "#296c9b"), ("Pollution", "#fd503f"), ("Resources", "#aadfff"),
              ("Factory", "#f1f4f6"), ("Threats", "#ff54b7"))
    for i, (label, color) in enumerate(legend):
        x = 10 + i * 88
        _rect(root, x, map_h + 24, 10, 10, color)
        _element(text, "text", x=x + 14, y=map_h + 34).text = label
    _element(text, "text", x=10, y=map_h + 51).text = "Dashed: fogged   •   Dark: uncharted   •   North is up"
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)
