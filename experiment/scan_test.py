# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "trimesh", "shapely", "networkx", "usd-core"]
# ///
"""棒状の物の3Dスキャンから寸法を出し、繰り返し精度を判定する。通信はしない。

  uv run scan_test.py phantom curved.stl
  uv run scan_test.py measure scan-20270101-101500-45s.usdz --table --series curved --stage table
  uv run scan_test.py measure b01.usdz --table --series balloon --stage size --state 小 --tape 98 97
  uv run scan_test.py fail --series curved --stage table
  uv run scan_test.py judge
"""
import argparse
import csv
import math
import re
import statistics
import sys
import tomllib
from pathlib import Path

import numpy as np
import trimesh
from scipy.spatial import ConvexHull, QhullError
from scipy.stats import chi2

HERE = Path(__file__).resolve().parent
METRICS = ["length_mm", "girth_mm", "volume_ml", "bend_deg"]
LABELS = {"length_mm": "長さ(mm)", "girth_mm": "周囲(mm)", "volume_ml": "体積(%)", "bend_deg": "曲がり(度)"}
FIELDS = ["series", "stage", "state", "file", "ok", "sec", *METRICS, "girth_each", "tape_before", "tape_after"]
UNIT_TO_MM = {"m": 1000.0, "cm": 10.0, "mm": 1.0}
SAMPLES = 200_000
STATIONS = 100


# ---------- 読み込み ----------

def load_mesh(path: Path, unit: str) -> trimesh.Trimesh:
    """メッシュを mm 単位で読む。USD 系はファイル内の単位と上方向を使う(Y を上にそろえる)。"""
    if path.suffix.lower() not in {".usdz", ".usd", ".usdc", ".usda"}:
        mesh = trimesh.load(path, force="mesh")
        mesh.apply_scale(UNIT_TO_MM[unit])
        return mesh

    from pxr import Usd, UsdGeom

    stage = Usd.Stage.Open(str(path))
    cache = UsdGeom.XformCache()
    parts = []
    for prim in stage.Traverse():
        if not prim.IsA(UsdGeom.Mesh):
            continue
        geom = UsdGeom.Mesh(prim)
        points = np.array(geom.GetPointsAttr().Get(), dtype=float)
        counts = np.array(geom.GetFaceVertexCountsAttr().Get())
        index = np.array(geom.GetFaceVertexIndicesAttr().Get())
        matrix = np.array(cache.GetLocalToWorldTransform(prim))  # 行ベクトル形式
        points = (np.c_[points, np.ones(len(points))] @ matrix)[:, :3]
        faces, start = [], 0
        for count in counts:
            face = index[start:start + count]
            faces += [[face[0], face[i], face[i + 1]] for i in range(1, count - 1)]
            start += count
        parts.append(trimesh.Trimesh(points, faces, process=True))
    if not parts:
        sys.exit(f"{path.name}: メッシュが入っていません")
    mesh = trimesh.util.concatenate(parts)
    mesh.apply_scale(UsdGeom.GetStageMetersPerUnit(stage) * 1000.0)
    if UsdGeom.GetStageUpAxis(stage) == UsdGeom.Tokens.z:
        mesh.apply_transform(trimesh.transformations.rotation_matrix(-math.pi / 2, [1, 0, 0]))
    return mesh


def split_table(mesh: trimesh.Trimesh, clearance: float, rng):
    """一番広い平面(机・台紙)を探し、そこから突き出た物体だけを (物体, 平面の点, 法線) で返す。向きは問わない。"""
    points = trimesh.sample.sample_surface(mesh, 20_000, seed=0)[0]
    best = None
    for _ in range(2000):
        a, b, c = points[rng.choice(len(points), 3, replace=False)]
        normal = np.cross(b - a, c - a)
        size = np.linalg.norm(normal)
        if size < 1e-6:
            continue
        inlier = np.abs((points - a) @ (normal / size)) < 1.0
        if best is None or inlier.sum() > best.sum():
            best = inlier
    if best.mean() < 0.1:
        sys.exit("机や台紙の平面が見つかりません。根元で切り取ってから --table なしで測ってください")
    origin = points[best].mean(axis=0)
    normal = np.linalg.svd(points[best] - origin, full_matrices=False)[2][2]
    # 平面の両側のうち、横への広がりが小さい側が棒状の物体(反対側は体や机の裏)
    height = (points - origin) @ normal
    spread = {}
    for sign in (1, -1):
        side = points[height * sign > clearance]
        if len(side) > 100:
            spread[sign] = np.linalg.norm(np.std(side - np.outer((side - origin) @ normal, normal), axis=0))
    if not spread:
        sys.exit("平面から突き出た物体が見つかりません")
    normal = normal * min(spread, key=spread.get)
    return mesh.slice_plane(origin + normal * clearance, normal), origin, normal


def pick_part(mesh: trimesh.Trimesh, table=None) -> trimesh.Trimesh:
    """計測する部品を選ぶ。台があれば、高さ÷幅が最大の(一番細長く立っている)もの。なければ一番大きいもの。"""
    mesh.merge_vertices()
    parts = [p for p in mesh.split(only_watertight=False) if len(p.faces) > 50]
    if not parts:
        return mesh
    if not table:
        return max(parts, key=lambda p: p.area)
    origin, normal = table

    def slenderness(part):
        height = (part.vertices - origin) @ normal
        return height.max() / np.ptp(part.vertices - np.outer(height, normal), axis=0).max()

    return max(parts, key=slenderness)


# ---------- 計測 ----------

def section(mesh, origin, normal, reach):
    """断面を凸包でとる(巻き尺を巻いた状態と同じ)。(周囲, 面積, 中心) を返す。"""
    lines = trimesh.intersections.mesh_plane(mesh, normal, origin)
    points = np.asarray(lines).reshape(-1, 3)
    if len(points):
        points = points[np.linalg.norm(points - origin, axis=1) < reach]
    if len(points) < 6:
        return None
    side = np.cross(normal, [1.0, 0, 0] if abs(normal[0]) < 0.9 else [0, 1.0, 0])
    side /= np.linalg.norm(side)
    basis = np.stack([side, np.cross(normal, side)])
    flat = (points - origin) @ basis.T
    try:
        hull = ConvexHull(flat)
    except QhullError:
        return None
    ring = flat[hull.vertices]
    x, y = ring.T
    x2, y2 = np.roll(x, -1), np.roll(y, -1)
    cross = x * y2 - x2 * y
    center = np.array([((x + x2) * cross).sum(), ((y + y2) * cross).sum()]) / (3 * cross.sum())
    return hull.area, hull.volume, origin + center @ basis  # 2次元では area=周長, volume=面積


def unit_vec(v):
    return v / np.linalg.norm(v)


def straight_dir(points):
    """点の並びに当てはめた直線の向き。"""
    axis = np.linalg.svd(points - points.mean(axis=0), full_matrices=False)[2][0]
    return axis * np.sign(axis @ (points[-1] - points[0]))


class Centerline:
    """中心線。両端は接線方向にまっすぐ延ばす。s は根元からの道のり(mm)。"""

    def __init__(self, points, degree=3):
        step = np.r_[0, np.cumsum(np.linalg.norm(np.diff(points, axis=0), axis=1))]
        self.end = step[-1]
        fit = [np.polynomial.Polynomial.fit(step, points[:, i], degree) for i in range(3)]
        self.pos = lambda s: np.array([p(s) for p in fit])
        # 向きは1点の傾きではなく前後15%の区間で決める(端で曲線が暴れても、向きが飛ばない)
        window = 0.15 * self.end

        def direction(s):
            s = np.clip(s, 0, self.end)
            return unit_vec(self.pos(min(s + window, self.end)) - self.pos(max(s - window, 0)))

        self.dir = direction

    def at(self, s):
        inner = np.clip(s, 0, self.end)
        return self.pos(inner) + self.dir(s) * (s - inner)


def measure(mesh, up, cfg, table=None, skip=0.0):
    """skip は根元の張り出しの高さ(mm)。長さは台の面から測り、周囲・体積・曲がりは skip より上だけで測る。"""
    points = trimesh.sample.sample_surface(mesh, SAMPLES, seed=0)[0]
    axis = np.linalg.svd(points[::20] - points.mean(axis=0), full_matrices=False)[2][0]
    axis *= np.sign(axis @ (table[1] if table else up)) or 1.0
    along = (points - points.mean(axis=0)) @ axis
    width = 2 * np.sqrt(np.median(np.sum((points - points.mean(axis=0) - np.outer(along, axis)) ** 2, axis=1)))
    reach = 2.5 * width

    low, high = np.percentile(along, [0.05, 99.95])
    found = [section(mesh, points.mean(axis=0) + axis * h, axis, reach)
             for h in np.linspace(low, high, 42)[3:-3]]
    line = Centerline(np.array([f[2] for f in found if f]))

    for _ in range(5):
        base, tip = ends(points, line, table)
        # 丸い先端では断面から向きが決まらず、根元の切り口のそばでは断面が欠けるので、中心線の当てはめに使わない
        diameter = np.median([f[0] for f in found if f]) / math.pi
        found = [section(mesh, line.at(s), line.dir(s), reach)
                 for s in np.linspace(base + skip + diameter * 0.3, tip - diameter * 0.6, 46)]
        if sum(f is not None for f in found) < 12:
            sys.exit("棒状の形として読み取れませんでした。写り方か --skip-base を確認してください")
        line = Centerline(np.array([f[2] for f in found if f]))
    base, tip = ends(points, line, table)
    length = tip - base
    shaft = length - skip

    def cut(ratio):
        s = base + skip + shaft * ratio
        return section(mesh, line.at(s), line.dir(s), reach)

    areas = [(cut((i + 0.5) / STATIONS) or (0, 0))[1] for i in range(STATIONS)]
    if table:  # 切り口のそばは断面が欠けるので、すぐ上の断面で埋める
        gap = math.ceil(max(cfg["table_clearance_mm"] * 1.5, diameter * 0.15 if skip else 0) / shaft * STATIONS)
        areas[:gap] = [areas[gap]] * gap
    girths = [c[0] if (c := cut(r)) else math.nan for r in cfg["girth_positions"]]
    # 曲がり: 根元側と先端側の1/3ずつに直線を当てはめ、その角度差をとる(1点の向きより荒れに強い)
    centers = np.array([f[2] for f in found if f])
    third = len(centers) // 3
    start, stop = (straight_dir(part) for part in (centers[:third], centers[-third:]))
    return {
        "length_mm": length,
        "girth_mm": float(np.mean(girths)),
        "volume_ml": float(np.mean(areas)) * shaft / 1000,
        "bend_deg": math.degrees(math.acos(np.clip(start @ stop, -1, 1))),
        "girth_each": " ".join(f"{g:.1f}" for g in girths),
    }


def ends(points, line, table):
    """中心線に沿った根元と先端の位置。"""
    tip_dir, tip_pos = line.dir(line.end), line.pos(line.end)
    tip = line.end + np.percentile((points - tip_pos) @ tip_dir, 99.95)
    base_dir, base_pos = line.dir(0), line.pos(0)
    if table:
        origin, normal = table
        return ((origin - base_pos) @ normal) / (base_dir @ normal), tip
    return np.percentile((points - base_pos) @ base_dir, 0.05), tip


# ---------- 模型 ----------

def make_phantom(length=150.0, diameter=38.0, bend=30.0, dome=True, rings=300, sides=128):
    """根元1/4と先端1/4がまっすぐで、中央だけ曲がった棒(Y が上)。"""
    radius = diameter / 2
    s = np.linspace(0, length, rings)
    if dome:  # 先端の丸みを滑らかにする
        s = np.unique(np.r_[s, length - radius + radius * np.sin(np.linspace(0, math.pi / 2, 40))])
    turn = np.radians(bend) * np.clip((s / length - 0.25) / 0.5, 0, 1)
    heading = np.c_[np.sin(turn), np.cos(turn), np.zeros_like(s)]
    mid = (heading[1:] + heading[:-1]) / 2 * np.diff(s)[:, None]
    center = np.r_[[[0, 0, 0]], np.cumsum(mid, axis=0)]
    over = np.clip(s - (length - radius), 0, radius) if dome else np.zeros_like(s)
    r = np.sqrt(np.maximum(radius**2 - over**2, 1e-6))
    angle = np.linspace(0, 2 * math.pi, sides, endpoint=False)
    side = np.c_[np.cos(turn), -np.sin(turn), np.zeros_like(s)]
    rim = side[:, None] * np.cos(angle)[None, :, None] + np.array([0, 0, 1.0]) * np.sin(angle)[None, :, None]
    ring = center[:, None] + rim * r[:, None, None]
    vertices = np.r_[ring.reshape(-1, 3), center[[0]], center[[-1]]]
    n, faces = len(s), []
    for i in range(n - 1):
        for j in range(sides):
            a, b = i * sides + j, i * sides + (j + 1) % sides
            faces += [[a, b, a + sides], [b, b + sides, a + sides]]
    for j in range(sides):
        k = (j + 1) % sides
        faces += [[n * sides, k, j], [n * sides + 1, (n - 1) * sides + j, (n - 1) * sides + k]]
    mesh = trimesh.Trimesh(vertices, faces)
    mesh.fix_normals()
    return mesh


# ---------- 記録と判定 ----------

def append_row(path: Path, row: dict):
    new = not path.exists()
    with path.open("a", newline="", encoding="utf-8-sig" if new else "utf-8") as f:
        writer = csv.DictWriter(f, FIELDS)
        if new:
            writer.writeheader()
        writer.writerow(row)


def tape_drift(row):
    """撮影前後の巻き尺の差(mm)。測っていなければ 0。"""
    return abs(float(row["tape_after"]) - float(row["tape_before"])) if row["tape_before"] else 0.0


def judge_size(series, group, config):
    """膨らみ具合を変えた物で、巻き尺の変化にスキャンの変化が追いつくかを見る。"""
    limit = config["limits"]["size"]
    good = [r for r in group if r["ok"] == "1" and r["tape_before"]]
    print(f"\n== size / {series}  有効 {len(good)}/{len(group)} 回 ==")
    tape = np.array([(float(r["tape_before"]) + float(r["tape_after"])) / 2 for r in good])
    if len({r["state"] for r in good}) < 3 or len(good) < 9:
        print("  3段階以上・合計9回以上そろうまで判定しません")
        return
    middle = config["measure"]["girth_positions"].index(0.5)
    scan = np.array([float(r["girth_each"].split()[middle]) for r in good])
    slope, shift = np.polyfit(tape, scan, 1)
    residual = np.std(scan - slope * tape - shift, ddof=2)
    checks = [abs(slope - 1) <= limit["slope"], residual <= limit["sd"]]
    print(f"  巻き尺の周囲 {tape.min():.0f}〜{tape.max():.0f} mm")
    print(f"  変化の追従    巻き尺10mmの変化をスキャンは {slope * 10:.1f} mm と測る (±{limit['slope'] * 10:.1f})  → {'合格' if checks[0] else '不合格'}")
    print(f"  ばらつき      {residual:.2f} mm (≤{limit['sd']})  → {'合格' if checks[1] else '不合格'}")
    print(f"  総合: {'合格' if all(checks) else '不合格'}")


def judge(rows, config):
    rule = config["judge"]
    groups = {}
    for row in rows:
        if tape_drift(row) > rule["max_drift_mm"]:
            print(f"無効: {row['file']}(撮影中に周囲が {tape_drift(row):.1f} mm 変化)")
            continue
        groups.setdefault((row["stage"], row["series"]), []).append(row)
    for (stage, series), group in groups.items():
        if stage == "size":
            judge_size(series, group, config)
            continue
        good = [r for r in group if r["ok"] == "1"]
        print(f"\n== {stage} / {series}  成功 {len(good)}/{len(group)} 回 ==")
        rate = len(good) / len(group)
        verdicts = ["合格" if rate >= rule["min_success_rate"] else "不合格"]
        print(f"  成功率        {rate:.0%}  → {verdicts[0]}")
        secs = [float(r["sec"]) for r in good if r["sec"]]
        if secs:
            verdicts.append("合格" if statistics.median(secs) <= rule["max_capture_sec"] else "不合格")
            print(f"  撮影時間      中央値 {statistics.median(secs):.0f} 秒  → {verdicts[-1]}")
        if len(good) < 3:
            print("  成功が3回未満なので寸法は判定しません")
            continue
        truth = dict(config["truth"].get(series, {}))
        if {"length_mm", "girth_mm"} <= truth.keys():
            shaft = truth["length_mm"] - truth.get("skip_base_mm", 0)
            truth.setdefault("volume_ml", shaft * truth["girth_mm"] ** 2 / (4 * math.pi) / 1000)
        n = len(good)
        spread = math.sqrt((n - 1) / chi2.ppf(0.05, n - 1))  # ばらつきの真の値がありうる上限(95%)の倍率
        for metric in METRICS:
            values = [float(r[metric]) for r in good]
            mean, sd = statistics.mean(values), statistics.stdev(values)
            limit = config["limits"][stage][metric]
            to_limit = 100 / (truth.get(metric) or mean) if metric == "volume_ml" else 1.0
            sd *= to_limit
            bias = (mean - truth[metric]) * to_limit if metric in truth else None
            if bias is not None and abs(bias) > limit["bias"]:
                verdict = "不合格(ずれ)"
            elif sd > limit["sd"]:
                verdict = f"{rule['average_of']}回平均なら合格" if sd <= limit["sd"] * math.sqrt(rule["average_of"]) else "不合格(ばらつき)"
            elif sd * spread <= limit["sd"] or n >= rule["enough_n"]:
                verdict = "合格"
            else:
                verdict = "暫定合格(回数を追加)"
            verdicts.append(verdict)
            shift = "   -  " if bias is None else f"{bias:+6.2f}"
            print(f"  {LABELS[metric]:<8}\t平均 {mean:7.1f}  ずれ {shift} (±{limit['bias']})  ばらつき {sd:5.2f} (≤{limit['sd']})"
                  f"  見分けられる変化 {1.96 * math.sqrt(2) * sd:5.1f}  → {verdict}")
        if any(v.startswith("不合格") for v in verdicts):
            total = "不合格"
        else:
            total = "合格" if all(v == "合格" for v in verdicts) else "条件付き(上の内訳を参照)"
        print(f"  総合: {total}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--config", type=Path, default=HERE / "config.toml")
    parser.add_argument("--csv", type=Path, default=HERE / "results.csv")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("phantom", help="曲がった模型の STL(mm)を書き出す")
    p.add_argument("out", type=Path)

    p = sub.add_parser("measure", help="スキャン1件を計測する")
    p.add_argument("scan", type=Path)
    p.add_argument("--unit", choices=UNIT_TO_MM, default="m", help="USD 以外のファイルの単位")
    p.add_argument("--up", choices=["y", "z"], default="y", help="USD 以外のファイルの上方向")
    p.add_argument("--table", action="store_true", help="机や台紙も写っている(その面を根元とする。向きは問わない)")
    p.add_argument("--scale", type=float, default=1.0, help="縮尺の補正。カードの実寸 85.6 ÷ スキャン上の長さ")
    p.add_argument("--skip-base", type=float, help="根元の張り出しの高さ(mm)。省略すると config.toml の skip_base_mm")
    p.add_argument("--series", help="config.toml の [truth.*] の名前。付けると CSV に記録する")
    p.add_argument("--stage", choices=["table", "size", "body"], default="table")
    p.add_argument("--sec", default="", help="撮影秒数。省略するとファイル名の末尾(-45s など)から読む")
    p.add_argument("--state", default="", help="膨らみ具合などの状態")
    p.add_argument("--tape", type=float, nargs=2, metavar=("前", "後"), default=("", ""), help="撮影前後に巻き尺で測った中央の周囲(mm)")

    p = sub.add_parser("fail", help="撮影の失敗を1回として記録する")
    p.add_argument("--series", required=True)
    p.add_argument("--stage", choices=["table", "size", "body"], default="table")

    sub.add_parser("judge", help="CSV を合格ラインと比べる")
    args = parser.parse_args()
    config = tomllib.loads(args.config.read_text(encoding="utf-8"))

    if args.command == "phantom":
        make_phantom().export(args.out)
        print(f"{args.out} を書き出しました(長さ150mm、直径38mm、曲がり30度)")
    elif args.command == "measure":
        up = np.array([0, 0, 1.0]) if args.up == "z" and not args.scan.suffix.lower().startswith(".usd") else np.array([0, 1.0, 0])
        mesh = load_mesh(args.scan, args.unit)
        mesh.apply_scale(args.scale)
        table, skip = None, 0.0
        if args.table:
            skip = args.skip_base
            if skip is None:
                skip = config["truth"].get(args.series, {}).get("skip_base_mm", 0.0)
            mesh, *table = split_table(mesh, config["measure"]["table_clearance_mm"], np.random.default_rng(0))
        part = pick_part(mesh, table)
        if skip:  # 模型を選んだ後で切る(先に切ると、周りの物の尖った先を模型と取り違える)
            part = pick_part(part.slice_plane(table[0] + table[1] * skip, table[1]), table)
        print(f"面の数 {len(part.faces)}(平均の辺 {part.edges_unique_length.mean():.1f} mm)")
        result = measure(part, up, config["measure"], table, skip)
        for key in METRICS:
            print(f"{key:10} {result[key]:8.1f}")
        print("位置ごとの周囲", result["girth_each"])
        if args.series:
            row = {k: round(result[k], 2) for k in METRICS}
            named = re.search(r"-(\d+)s(?:-\d+p)?$", args.scan.stem)
            seconds = args.sec or (named[1] if named else "")
            append_row(args.csv, {**row, "girth_each": result["girth_each"], "series": args.series,
                                  "stage": args.stage, "file": args.scan.name, "ok": 1, "sec": seconds,
                                  "state": args.state, "tape_before": args.tape[0], "tape_after": args.tape[1]})
    elif args.command == "fail":
        append_row(args.csv, {"series": args.series, "stage": args.stage, "ok": 0})
    else:
        with args.csv.open(encoding="utf-8-sig") as f:
            judge(list(csv.DictReader(f)), config)


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    main()
