#!/usr/bin/env python3
"""
lpunpack.py - Android dynamic partition (super.img) unpacker.

AOSP の liblp メタデータ形式 (system/core/fs_mgr/liblp) を読み取り、
super.img (raw / 非 sparse) から論理パーティションのイメージを取り出します。
sparse イメージの場合は先に simg2img で raw に変換してください。

使い方:
  lpunpack.py super.img OUT_DIR                # 全パーティション (サイズ 0 は除く)
  lpunpack.py super.img OUT_DIR -p system_a -p vendor_a
  lpunpack.py super.img --info                 # メタデータを JSON で表示
"""
import argparse
import json
import os
import struct
import sys

SECTOR = 512
LP_PARTITION_RESERVED_BYTES = 4096
LP_METADATA_GEOMETRY_SIZE = 4096
GEOMETRY_MAGIC = 0x616C4467
HEADER_MAGIC = 0x414C5030
TARGET_TYPE_LINEAR = 0
TARGET_TYPE_ZERO = 1
ATTR_READONLY = 1 << 0
ATTR_SLOT_SUFFIXED = 1 << 1


class LpError(Exception):
    pass


def _cstr(b):
    return b.split(b"\0", 1)[0].decode("ascii", "replace")


def read_geometry(f):
    f.seek(LP_PARTITION_RESERVED_BYTES)
    raw = f.read(LP_METADATA_GEOMETRY_SIZE)
    magic, struct_size = struct.unpack_from("<II", raw, 0)
    if magic != GEOMETRY_MAGIC:
        raise LpError("super のジオメトリ magic が一致しません (sparse イメージなら simg2img で raw に変換してください)")
    metadata_max_size, slot_count, block_size = struct.unpack_from("<III", raw, 40)
    return {
        "metadata_max_size": metadata_max_size,
        "metadata_slot_count": slot_count,
        "logical_block_size": block_size,
    }


def read_metadata(f, geometry, slot=0):
    offset = (LP_PARTITION_RESERVED_BYTES + LP_METADATA_GEOMETRY_SIZE * 2
              + geometry["metadata_max_size"] * slot)
    f.seek(offset)
    hdr = f.read(256)
    magic, major, minor, header_size = struct.unpack_from("<IHHI", hdr, 0)
    if magic != HEADER_MAGIC:
        raise LpError("メタデータヘッダの magic が一致しません")
    tables_size, = struct.unpack_from("<I", hdr, 44)
    # 4 つのテーブル記述子 (offset, num_entries, entry_size)
    descs = [struct.unpack_from("<III", hdr, 80 + i * 12) for i in range(4)]
    f.seek(offset + header_size)
    tables = f.read(tables_size)

    def entries(i):
        off, num, size = descs[i]
        return [tables[off + n * size: off + (n + 1) * size] for n in range(num)]

    partitions = []
    for e in entries(0):
        name = _cstr(e[0:36])
        attrs, first_ext, num_ext, group = struct.unpack_from("<IIII", e, 36)
        partitions.append({"name": name, "attributes": attrs,
                           "first_extent": first_ext, "num_extents": num_ext,
                           "group_index": group})
    extents = []
    for e in entries(1):
        num_sectors, ttype, tdata, tsrc = struct.unpack_from("<QIQI", e, 0)
        extents.append({"num_sectors": num_sectors, "target_type": ttype,
                        "target_data": tdata, "target_source": tsrc})
    groups = []
    for e in entries(2):
        name = _cstr(e[0:36])
        flags, max_size = struct.unpack_from("<IQ", e, 36)
        groups.append({"name": name, "flags": flags, "maximum_size": max_size})
    block_devices = []
    for e in entries(3):
        first_sector, alignment, align_off, size = struct.unpack_from("<QIIQ", e, 0)
        name = _cstr(e[24:60])
        block_devices.append({"name": name, "first_logical_sector": first_sector,
                              "size": size})

    for p in partitions:
        exts = extents[p["first_extent"]: p["first_extent"] + p["num_extents"]]
        p["extents"] = exts
        p["size"] = sum(x["num_sectors"] for x in exts) * SECTOR
        p["group"] = groups[p["group_index"]]["name"] if p["group_index"] < len(groups) else "?"
    return {"version": f"{major}.{minor}", "partitions": partitions,
            "groups": groups, "block_devices": block_devices}


def extract_partition(f, part, out_path, chunk=16 * 1024 * 1024):
    with open(out_path, "wb") as out:
        for ext in part["extents"]:
            remaining = ext["num_sectors"] * SECTOR
            if ext["target_type"] == TARGET_TYPE_LINEAR:
                if ext["target_source"] != 0:
                    raise LpError(f"{part['name']}: 複数ブロックデバイスの super には未対応です")
                f.seek(ext["target_data"] * SECTOR)
                while remaining:
                    buf = f.read(min(chunk, remaining))
                    if not buf:
                        raise LpError(f"{part['name']}: super.img が途中で終わっています")
                    out.write(buf)
                    remaining -= len(buf)
            elif ext["target_type"] == TARGET_TYPE_ZERO:
                out.seek(remaining, os.SEEK_CUR)
                out.truncate()
            else:
                raise LpError(f"未知の extent 種別 {ext['target_type']}")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("super_img")
    ap.add_argument("out_dir", nargs="?")
    ap.add_argument("-p", "--partition", action="append", default=[],
                    help="取り出すパーティション名 (複数指定可)")
    ap.add_argument("--slot", type=int, default=0, help="読むメタデータスロット (既定 0)")
    ap.add_argument("--info", action="store_true", help="メタデータを JSON で出力して終了")
    args = ap.parse_args(argv)

    with open(args.super_img, "rb") as f:
        geo = read_geometry(f)
        meta = read_metadata(f, geo, args.slot)
        meta["geometry"] = geo
        if args.info:
            for p in meta["partitions"]:
                p.pop("extents", None)
            json.dump(meta, sys.stdout, indent=2, ensure_ascii=False)
            print()
            return 0
        if not args.out_dir:
            ap.error("OUT_DIR が必要です (または --info)")
        os.makedirs(args.out_dir, exist_ok=True)
        wanted = set(args.partition)
        names = {p["name"] for p in meta["partitions"]}
        missing = wanted - names
        if missing:
            print(f"警告: super に存在しないパーティション: {', '.join(sorted(missing))}", file=sys.stderr)
        for p in meta["partitions"]:
            if wanted and p["name"] not in wanted:
                continue
            if p["size"] == 0:
                continue
            out = os.path.join(args.out_dir, p["name"] + ".img")
            print(f"  {p['name']:<24} {p['size'] / 1048576:10.1f} MiB  -> {out}")
            extract_partition(f, p, out)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except LpError as e:
        print(f"エラー: {e}", file=sys.stderr)
        sys.exit(1)
