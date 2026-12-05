#!/usr/bin/env python3
"""OpenStreetMap（Overpass API）から車で走れる道だけを取り、ナビ用の軽いバイナリ graph.bin を作る。

GitHub Actions から navi-app/ で実行する:  python3 tools/build_graph.py assets/graph.bin
形式（全部リトルエンディアン）:
  'NAVG' / N(int32) / E(int32)
  lat[N] int32（度×1e6） / lng[N] int32 / off[N+1] int32 / to[E] int32 / cost[E] uint16（0.1秒単位）
  辺は出発点の番号順（CSR形式）。一方通行は片方向だけ入れてある。
  そのあとに道路名: nameId[E] uint16（0=名前なし） / 名前の数 K(int32) / K個の（長さ uint16 + UTF-8）。番号1が先頭の名前。
"""
import json
import math
import re
import struct
import sys
import time
import urllib.parse
import urllib.request
from array import array

# 南, 西, 北, 東（境港・松江・米子あたり）
BBOX = (35.35, 133.00, 35.60, 133.35)
SPEED = {  # km/h（道の種類ごとの目安。上限80で頭打ち）
    "motorway": 80, "motorway_link": 50, "trunk": 60, "trunk_link": 40,
    "primary": 50, "primary_link": 35, "secondary": 40, "secondary_link": 30,
    "tertiary": 35, "tertiary_link": 28, "unclassified": 30, "residential": 25,
    "living_street": 12, "service": 10,
}
ENDPOINTS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://overpass.private.coffee/api/interpreter",
]


def road_label(t):
    """OSMのタグから「国道9号」「県道285号」のような短い道路名を作る。なければ空"""
    name = t.get("name", "")
    m = re.search(r"(国道|県道|道道|府道|都道)\s*(\d+)\s*号", name)
    if m:
        return m.group(1) + m.group(2) + "号"
    ref = t.get("ref", "").split(";")[0].strip()
    m = re.match(r"^(?:R|国道)?(\d+)$", ref)
    if m:
        hw = t.get("highway", "")
        if hw in ("trunk", "trunk_link", "motorway"):
            return "国道" + m.group(1) + "号"
        return m.group(1) + "号線"
    if name and len(name) <= 12:
        return name
    return ""


def post(q):
    data = urllib.parse.urlencode({"data": q}).encode()
    last = None
    for rnd in range(3):
        for url in ENDPOINTS:
            try:
                req = urllib.request.Request(url, data=data, headers={"User-Agent": "chako-navi-app-build/1.0"})
                with urllib.request.urlopen(req, timeout=700) as r:
                    return json.load(r)
            except Exception as ex:  # noqa
                last = ex
                print("overpass失敗:", url, ex, file=sys.stderr)
                time.sleep(10)
    raise RuntimeError("Overpass から取れませんでした: %s" % last)


def build_pois(out):
    """コンビニ・ガソリンスタンド・トイレの位置を pois.json にする（失敗しても道路データは作る）"""
    s, w, n, e = BBOX
    bb = f"({s},{w},{n},{e})"
    q = (f'[out:json][timeout:180];(nwr["shop"="convenience"]{bb};nwr["amenity"="fuel"]{bb};'
         f'nwr["amenity"="toilets"]{bb};);out center tags;')
    rows = []
    try:
        j = post(q)
        for el in j["elements"]:
            t = el.get("tags", {})
            c = el.get("center") or {"lat": el.get("lat"), "lon": el.get("lon")}
            if c.get("lat") is None:
                continue
            kind = "c" if t.get("shop") == "convenience" else "g" if t.get("amenity") == "fuel" else "t"
            name = t.get("name", "") or t.get("brand", "")
            rows.append([kind, round(c["lat"], 6), round(c["lon"], 6), name])
    except Exception as ex:  # noqa
        print("施設データは取れませんでした:", ex, file=sys.stderr)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(rows, f, ensure_ascii=False, separators=(",", ":"))
    print("施設:", len(rows), "件")


def fetch():
    s, w, n, e = BBOX
    hw = "|".join(SPEED)
    q = (f'[out:json][timeout:600];way["highway"~"^({hw})$"]'
         f'["access"!~"^(no|private)$"]["motor_vehicle"!~"^(no|private)$"]'
         f'["service"!~"^(emergency_access|parking_aisle)$"]({s},{w},{n},{e});out body;>;out skel qt;')
    data = urllib.parse.urlencode({"data": q}).encode()
    last = None
    for rnd in range(3):
        for url in ENDPOINTS:
            try:
                req = urllib.request.Request(url, data=data, headers={"User-Agent": "chako-navi-app-build/1.0"})
                with urllib.request.urlopen(req, timeout=700) as r:
                    return json.load(r)
            except Exception as ex:  # noqa
                last = ex
                print("overpass失敗:", url, ex, file=sys.stderr)
                time.sleep(10)
    sys.exit("Overpass から取れませんでした: %s" % last)


def main(out):
    j = fetch()
    nodes, ways = {}, []
    for el in j["elements"]:
        if el["type"] == "node":
            nodes[el["id"]] = (el["lat"], el["lon"])
        elif el["type"] == "way":
            ways.append(el)
    print("ways", len(ways), "nodes", len(nodes))

    used = set()
    for w in ways:
        used.update(n for n in w["nodes"] if n in nodes)
    ids = sorted(used)
    idx = {nid: i for i, nid in enumerate(ids)}
    N = len(ids)

    edges = []  # (u, v, cost, 道路名の番号)
    labels = [""]
    label_id = {"": 0}
    for w in ways:
        t = w.get("tags", {})
        sp = SPEED.get(t.get("highway"), 25)
        m = re.match(r"^(\d+)$", t.get("maxspeed", ""))
        if m:
            sp = int(m.group(1))
        sp = max(5, min(sp, 80))
        ow = t.get("oneway", "")
        fwd, bwd = True, True
        if ow in ("yes", "1", "true") or t.get("junction") in ("roundabout", "circular") or t.get("highway") in ("motorway", "motorway_link"):
            bwd = False
        if ow == "-1":
            fwd, bwd = False, True
        lab = road_label(t)
        if lab not in label_id:
            label_id[lab] = len(labels)
            labels.append(lab)
        lid = label_id[lab]
        ns = [n for n in w["nodes"] if n in nodes]
        for a, b in zip(ns, ns[1:]):
            la1, lo1 = nodes[a]
            la2, lo2 = nodes[b]
            dy = (la2 - la1) * 111320.0
            dx = (lo2 - lo1) * 111320.0 * math.cos(math.radians(la1))
            d = math.hypot(dx, dy)
            c = min(65535, max(1, int(d / (sp / 3.6) * 10)))
            if fwd:
                edges.append((idx[a], idx[b], c, lid))
            if bwd:
                edges.append((idx[b], idx[a], c, lid))
    edges.sort(key=lambda e: e[0])
    E = len(edges)
    print("N", N, "E", E)

    lat = array("i", (round(nodes[i][0] * 1e6) for i in ids))
    lng = array("i", (round(nodes[i][1] * 1e6) for i in ids))
    off = array("i", [0]) * (N + 1)
    for u, _, _, _ in edges:
        off[u + 1] += 1
    for i in range(N):
        off[i + 1] += off[i]
    to = array("i", (e[1] for e in edges))
    cost = array("H", (e[2] for e in edges))
    nid = array("H", (e[3] for e in edges))
    assert len(labels) < 65535
    for a in (lat, lng, off, to, cost, nid):
        assert a.itemsize in (2, 4)
    import sys as _s
    if _s.byteorder != "little":
        for a in (lat, lng, off, to, cost, nid):
            a.byteswap()
    with open(out, "wb") as f:
        f.write(b"NAVG" + struct.pack("<ii", N, E))
        for a in (lat, lng, off, to, cost, nid):
            a.tofile(f)
        f.write(struct.pack("<i", len(labels) - 1))
        for lab in labels[1:]:
            b = lab.encode("utf-8")
            f.write(struct.pack("<H", len(b)) + b)
    import os
    print("書き出し:", out, os.path.getsize(out) // 1024, "KB")


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "assets/graph.bin"
    main(out)
    build_pois(out.rsplit("/", 1)[0] + "/pois.json" if "/" in out else "pois.json")
