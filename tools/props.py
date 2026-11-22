#!/usr/bin/env python3
"""
props.py - build.prop を編集する小さなツール。

  props.py FILE get KEY
  props.py FILE set KEY=VALUE [KEY=VALUE ...]   # 既存行は置換、無ければ末尾に追加
  props.py FILE del KEY [KEY ...]               # KEY は末尾 * でプレフィックス一致
  props.py FILE merge OTHER_FILE                # OTHER_FILE の値で上書き/追加
"""
import sys


def load(path):
    with open(path, encoding="utf-8", errors="surrogateescape") as f:
        return f.read().splitlines()


def save(path, lines):
    with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.write("\n".join(lines) + "\n")


def key_of(line):
    s = line.strip()
    if not s or s.startswith("#") or "=" not in s:
        return None
    return s.split("=", 1)[0].strip()


def matches(key, pattern):
    if pattern.endswith("*"):
        return key.startswith(pattern[:-1])
    return key == pattern


def get(lines, key):
    val = None
    for line in lines:
        if key_of(line) == key:
            val = line.split("=", 1)[1]
    return val


def set_props(lines, pairs):
    for k, v in pairs:
        idx = [i for i, l in enumerate(lines) if key_of(l) == k]
        if idx:
            lines[idx[0]] = f"{k}={v}"
            for i in reversed(idx[1:]):
                del lines[i]
        else:
            lines.append(f"{k}={v}")
    return lines


def del_props(lines, patterns):
    return [l for l in lines
            if not (key_of(l) and any(matches(key_of(l), p) for p in patterns))]


def parse_pairs(items):
    pairs = []
    for it in items:
        if "=" not in it:
            raise SystemExit(f"KEY=VALUE 形式ではありません: {it}")
        k, v = it.split("=", 1)
        pairs.append((k.strip(), v))
    return pairs


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 2
    path, cmd, rest = argv[1], argv[2], argv[3:]
    lines = load(path)
    if cmd == "get":
        v = get(lines, rest[0])
        if v is None:
            return 1
        print(v)
        return 0
    if cmd == "set":
        save(path, set_props(lines, parse_pairs(rest)))
    elif cmd == "del":
        save(path, del_props(lines, rest))
    elif cmd == "merge":
        other = [(key_of(l), l.split("=", 1)[1]) for l in load(rest[0]) if key_of(l)]
        save(path, set_props(lines, other))
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
