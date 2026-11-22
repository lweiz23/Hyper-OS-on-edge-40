"""tools/ のテスト:  python3 -m unittest discover -s tests"""
import io
import json
import os
import struct
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from contextlib import redirect_stdout

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import lpunpack  # noqa: E402
import props  # noqa: E402
import flashfile  # noqa: E402

SECTOR = 512


def build_super(path, parts, group="main", group_max=64 << 20, metadata_max=65536, slots=2):
    """liblp 形式の最小限の super.img を作る。parts = [(name, [bytes or int(ゼロ長セクタ数)...])]"""
    first_data = 4096 + 4096 * 2 + metadata_max * slots * 2  # primary + backup
    first_data = (first_data + 1048575) // 1048576 * 1048576
    part_entries, extent_entries = b"", b""
    data_layout = []
    cursor = first_data
    n_ext = 0
    for name, chunks in parts:
        first = n_ext
        for c in chunks:
            if isinstance(c, int):
                extent_entries += struct.pack("<QIQI", c, lpunpack.TARGET_TYPE_ZERO, 0, 0)
            else:
                assert len(c) % SECTOR == 0
                extent_entries += struct.pack("<QIQI", len(c) // SECTOR, lpunpack.TARGET_TYPE_LINEAR,
                                              cursor // SECTOR, 0)
                data_layout.append((cursor, c))
                cursor += len(c)
            n_ext += 1
        part_entries += name.encode().ljust(36, b"\0") + struct.pack("<IIII", 1, first, n_ext - first, 1)
    groups = (b"default".ljust(36, b"\0") + struct.pack("<IQ", 0, 0)
              + group.encode().ljust(36, b"\0") + struct.pack("<IQ", 0, group_max))
    total = cursor + 1048576
    bdev = struct.pack("<QIIQ", first_data // SECTOR, 0, 0, total) + b"super".ljust(36, b"\0") + struct.pack("<I", 0)
    tables = part_entries + extent_entries + groups + bdev
    header_size = 256
    descs = [(0, len(parts), 52),
             (len(part_entries), n_ext, 24),
             (len(part_entries) + len(extent_entries), 2, 48),
             (len(part_entries) + len(extent_entries) + len(groups), 1, 64)]
    hdr = struct.pack("<IHHI", lpunpack.HEADER_MAGIC, 10, 2, header_size) + b"\0" * 32
    hdr += struct.pack("<I", len(tables)) + b"\0" * 32
    for d in descs:
        hdr += struct.pack("<III", *d)
    hdr = hdr.ljust(header_size, b"\0")
    geo = struct.pack("<II", lpunpack.GEOMETRY_MAGIC, 52) + b"\0" * 32 + struct.pack("<III", metadata_max, slots, 4096)
    with open(path, "wb") as f:
        f.truncate(total)
        f.seek(4096)
        f.write(geo)
        f.seek(4096 + 4096)
        f.write(geo)
        for s in range(slots):
            f.seek(4096 + 8192 + metadata_max * s)
            f.write(hdr + tables)
        for off, c in data_layout:
            f.seek(off)
            f.write(c)


class LpUnpackTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = self.tmp.name
        self.sys_a = os.urandom(SECTOR * 40) + os.urandom(SECTOR * 3)
        self.vendor_a1, self.vendor_a2 = os.urandom(SECTOR * 8), os.urandom(SECTOR * 5)
        self.super = os.path.join(self.d, "super.img")
        build_super(self.super, [
            ("system_a", [self.sys_a]),
            ("vendor_a", [self.vendor_a1, 4, self.vendor_a2]),   # 途中にゼロ領域
            ("system_b", []),                                     # サイズ 0
        ], group="mot_dynamic_partitions_a")

    def tearDown(self):
        self.tmp.cleanup()

    def test_info(self):
        buf = io.StringIO()
        with redirect_stdout(buf):
            lpunpack.main([self.super, "--info"])
        info = json.loads(buf.getvalue())
        sizes = {p["name"]: p["size"] for p in info["partitions"]}
        self.assertEqual(sizes["system_a"], len(self.sys_a))
        self.assertEqual(sizes["vendor_a"], SECTOR * 17)
        self.assertEqual(sizes["system_b"], 0)
        self.assertEqual(info["partitions"][0]["group"], "mot_dynamic_partitions_a")
        self.assertEqual(info["groups"][1]["maximum_size"], 64 << 20)

    def test_extract_all(self):
        out = os.path.join(self.d, "out")
        with redirect_stdout(io.StringIO()):
            lpunpack.main([self.super, out])
        self.assertEqual(sorted(os.listdir(out)), ["system_a.img", "vendor_a.img"])
        with open(os.path.join(out, "system_a.img"), "rb") as f:
            self.assertEqual(f.read(), self.sys_a)
        with open(os.path.join(out, "vendor_a.img"), "rb") as f:
            self.assertEqual(f.read(), self.vendor_a1 + b"\0" * SECTOR * 4 + self.vendor_a2)

    def test_extract_selected(self):
        out = os.path.join(self.d, "out")
        with redirect_stdout(io.StringIO()):
            lpunpack.main([self.super, out, "-p", "vendor_a"])
        self.assertEqual(os.listdir(out), ["vendor_a.img"])

    def test_not_super(self):
        bad = os.path.join(self.d, "bad.img")
        with open(bad, "wb") as f:
            f.write(b"\0" * 20000)
        with self.assertRaises(lpunpack.LpError):
            with open(bad, "rb") as f:
                lpunpack.read_geometry(f)


class PropsTest(unittest.TestCase):
    def test_set_del_merge(self):
        lines = ["# comment", "ro.a=1", "ro.b=2", "ro.a=3", "ro.miui.x=1", "ro.miui.y=2"]
        lines = props.set_props(lines, [("ro.a", "9"), ("ro.new", "x")])
        self.assertEqual(lines, ["# comment", "ro.a=9", "ro.b=2", "ro.miui.x=1", "ro.miui.y=2", "ro.new=x"])
        lines = props.del_props(lines, ["ro.miui.*", "ro.b"])
        self.assertEqual(lines, ["# comment", "ro.a=9", "ro.new=x"])
        self.assertEqual(props.get(lines, "ro.new"), "x")
        self.assertIsNone(props.get(lines, "ro.none"))

    def test_value_with_equals(self):
        self.assertEqual(props.get(["k=a=b"], "k"), "a=b")


class FeaturesTest(unittest.TestCase):
    def test_rules(self):
        with tempfile.TemporaryDirectory() as d:
            x = os.path.join(d, "dev.xml")
            r = os.path.join(d, "rules")
            with open(x, "w") as f:
                f.write('<?xml version="1.0" encoding="utf-8"?><features>'
                        '<bool name="support_fod">true</bool>'
                        '<integer-array name="fpsList"><item>120</item><item>60</item></integer-array>'
                        '<bool name="support_ir">true</bool></features>')
            with open(r, "w") as f:
                f.write("bool support_fod false  # comment\n"
                        "integer-array fpsList 144,120,90,60\n"
                        "delete support_ir\n")
            res = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "features.py"), x, r],
                                 capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, res.stderr)
            root = ET.parse(x).getroot()
            self.assertEqual(root.find("bool[@name='support_fod']").text, "false")
            self.assertEqual([i.text for i in root.find("integer-array[@name='fpsList']")],
                             ["144", "120", "90", "60"])
            self.assertIsNone(root.find("bool[@name='support_ir']"))


class FlashfileTest(unittest.TestCase):
    def test_flash_steps(self):
        with tempfile.TemporaryDirectory() as d:
            x = os.path.join(d, "flashfile.xml")
            with open(x, "w") as f:
                f.write('<flashing><steps><step operation="getvar" var="x"/>'
                        '<step operation="flash" partition="boot" filename="boot.img"/>'
                        '<step operation="erase" partition="userdata"/>'
                        '<step operation="flash" partition="vbmeta" filename="vbmeta.img"/></steps></flashing>')
            self.assertEqual(flashfile.flash_steps(x), [("boot", "boot.img"), ("vbmeta", "vbmeta.img")])


if __name__ == "__main__":
    unittest.main()
