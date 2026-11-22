#!/usr/bin/env python3
"""
flashfile.py - Motorola 純正ファームの flashfile.xml から書き込み手順を読み出します。

  flashfile.py flashfile.xml            # "partition filename" を 1 行ずつ出力 (operation="flash" のみ)
"""
import sys
import xml.etree.ElementTree as ET


def flash_steps(path):
    steps = []
    for step in ET.parse(path).getroot().iter("step"):
        if step.get("operation") != "flash":
            continue
        part, fn = step.get("partition"), step.get("filename")
        if part and fn:
            steps.append((part, fn))
    return steps


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(2)
    for part, fn in flash_steps(sys.argv[1]):
        print(part, fn)
