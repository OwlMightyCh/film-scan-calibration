"""Stock, paper, light and camera rules the catalogue builder needs.

The catalogue and the calibration packs build from these tables alone.
"""

# Every camera build on the release,
# in the interface's order.
PUBLISHED_CAMERAS = {
    "Canon_EOS_R5": "Canon EOS R5, R5 C",
    "Canon_EOS_R5m2": "Canon EOS R5 Mark II",
    "Fujifilm_GFX_100": "Fujifilm GFX 100, 100S",
    "Nikon_D850": "Nikon D850",
    "Sony_ILCE-7RM2": "Sony a7R II",
    "Sony_ILCE-7RM3": "Sony a7R III",
    "Sony_ILCE-7RM4": "Sony a7R IV, a7R V",
    "QHYCCD_QHY600M-PH": "QHYCCD QHY600M-PH",
    "monochrome": "Monochrome (general)",
}


def stock_label(key, name, is_ecn2):
    """Stock label; Vision3 product codes also name the film
    format (5219 is 35 mm, 7219 is 16 mm), so they are left out."""
    return "Vision3 %s" % key if is_ecn2 else name


def paper_label(ccg, stock):
    """The interface's paper name without the
    GUI's 'Paper: ' prefix."""
    text = ccg.paper_text(stock)
    prefix = "Paper: "
    return text[len(prefix):] if text.startswith(prefix) else text


def default_light(ccg, stock):
    return ccg.default_light(stock)


def stock_groups(ccg):
    """The stocks this copy can calibrate, in
    the C-41 and ECN-2 groups."""
    groups = [
        {"key": "c41", "label": "C-41", "stocks": []},
        {"key": "ecn2", "label": "ECN-2", "stocks": []},
    ]
    for key, name, ok, _why in ccg.stock_choices():
        if not ok:
            continue
        ecn2 = ccg.is_ecn2(key)
        groups[1 if ecn2 else 0]["stocks"].append({
            "key": key, "name": stock_label(key, name, ecn2), "available": True,
            "reason": ""})
    return groups
