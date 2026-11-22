#!/usr/bin/env python3
"""
features.py - HyperOS の device_features XML (product/etc/device_features/<codename>.xml) を
設定ファイルに従って書き換えます。

  features.py XML_FILE RULES_FILE

RULES_FILE の書式 (1 行 1 ルール、# 以降はコメント):
  bool          NAME  true|false
  integer       NAME  123
  string        NAME  text
  integer-array NAME  144,120,90,60
  string-array  NAME  a,b,c
  delete        NAME
"""
import sys
import xml.etree.ElementTree as ET

ARRAY_ITEM = "item"


def apply_rule(root, kind, name, value):
    existing = [e for e in root if e.get("name") == name]
    if not existing:
        print(f"  警告: 元の XML に無いキー (新規追加します): {name}", file=sys.stderr)
    if kind == "delete":
        for e in existing:
            root.remove(e)
        return
    for e in existing:
        root.remove(e)
    el = ET.SubElement(root, kind, {"name": name})
    if kind.endswith("-array"):
        for v in value.split(","):
            item = ET.SubElement(el, ARRAY_ITEM)
            item.text = v.strip()
    else:
        el.text = value


def parse_rules(path):
    rules = []
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split(None, 2)
            kind = parts[0]
            if kind not in ("bool", "integer", "string", "integer-array",
                            "string-array", "delete") or len(parts) < 2:
                raise SystemExit(f"{path}:{n}: 解釈できない行: {line}")
            if kind != "delete" and len(parts) < 3:
                raise SystemExit(f"{path}:{n}: 値がありません: {line}")
            rules.append((kind, parts[1], parts[2] if len(parts) > 2 else None))
    return rules


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    xml_path, rules_path = argv[1], argv[2]
    tree = ET.parse(xml_path)
    root = tree.getroot()
    for kind, name, value in parse_rules(rules_path):
        apply_rule(root, kind, name, value)
    ET.indent(tree, space="    ")
    tree.write(xml_path, encoding="utf-8", xml_declaration=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
