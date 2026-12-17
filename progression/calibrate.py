# -*- coding: utf-8 -*-
"""Kalibrerar VARDE-formeln mot den handsatta katalogen (Arsenal + Items P0-defs).
Ren offline-matte, ingen Studio-kontakt. Skriver calibration_report.txt."""
import math

def W(k, t, slot, w, h, v, st):
    d = dict(id=k, cat="weapon", tier=t, slot=slot, w=w, h=h, value=v)
    d.update(st)
    return d

def A(k, t, slot, w, h, v, ac, hp, cont=None):
    return dict(id=k, cat="armor", tier=t, slot=slot, w=w, h=h, value=v, ac=ac, hp=hp, cont=cont)

def AM(i, t, v, ms, pen):
    return dict(id=i, cat="ammo", tier=t, value=v, max_stack=ms, pen=pen)

weapons = [
    W("kar98k", 1, "primary", 6, 2, 900, dict(damage=72, pen=2, rpm=38, range=600, spread=1.1, bloom=0.65, mag=5, reload=3.8)),
    W("akm", 2, "primary", 5, 2, 1800, dict(damage=38, pen=2, rpm=600, range=350, spread=1.7, bloom=0.38, mag=30, reload=2.5)),
    W("colt_723_727", 3, "primary", 5, 2, 2600, dict(damage=33, pen=2, rpm=700, range=380, spread=1.2, bloom=0.26, mag=30, reload=2.2)),
    W("ak74m", 3, "primary", 5, 2, 2800, dict(damage=34, pen=2, rpm=650, range=380, spread=1.1, bloom=0.25, mag=30, reload=2.2)),
    W("aks74", 3, "primary", 4, 2, 2600, dict(damage=34, pen=2, rpm=650, range=360, spread=1.2, bloom=0.27, mag=30, reload=2.2)),
    W("colt_727", 3, "primary", 5, 2, 2700, dict(damage=33, pen=2, rpm=720, range=380, spread=1.1, bloom=0.25, mag=30, reload=2.2)),
    W("slr_ar15", 4, "primary", 5, 2, 4200, dict(damage=36, pen=2, rpm=750, range=420, spread=0.7, bloom=0.18, mag=30, reload=1.8)),
    W("honey_badger", 4, "primary", 4, 2, 4800, dict(damage=44, pen=3, rpm=800, range=320, spread=0.8, bloom=0.2, mag=30, reload=1.8, suppressed=True)),
    W("a9_91", 3, "primary", 3, 2, 2300, dict(damage=40, pen=2, rpm=700, range=220, spread=1.5, bloom=0.30, mag=20, reload=2.4)),
    W("as_val", 3, "primary", 5, 2, 3600, dict(damage=42, pen=2, rpm=900, range=300, spread=1.0, bloom=0.24, mag=20, reload=2.4, suppressed=True)),
    W("vss", 3, "primary", 5, 2, 3900, dict(damage=48, pen=2, rpm=320, range=450, spread=0.6, bloom=0.30, mag=10, reload=2.5, suppressed=True)),
    W("vsk94", 3, "primary", 5, 2, 3700, dict(damage=46, pen=2, rpm=300, range=450, spread=0.7, bloom=0.30, mag=20, reload=2.5, suppressed=True)),
    W("mp5", 2, "primary", 4, 2, 1500, dict(damage=24, pen=1, rpm=800, range=200, spread=1.6, bloom=0.3, mag=30, reload=2.2)),
    W("sr2m", 4, "primary", 3, 2, 3300, dict(damage=27, pen=2, rpm=900, range=220, spread=1.1, bloom=0.2, mag=30, reload=1.9)),
    W("winchester_sawn", 1, "primary", 4, 2, 700, dict(damage=11, pellets=8, pen=1, rpm=60, range=90, spread=5.8, bloom=0.6, mag=5, reload=3.6)),
    W("spas12", 2, "primary", 5, 2, 1900, dict(damage=13, pellets=8, pen=1, rpm=120, range=110, spread=5, bloom=0.5, mag=8, reload=4)),
    W("benelli_m4", 3, "primary", 5, 2, 2700, dict(damage=12, pellets=8, pen=1, rpm=180, range=120, spread=3.8, bloom=0.42, mag=7, reload=3.2)),
    W("xm1014", 4, "primary", 5, 2, 3400, dict(damage=12, pellets=8, pen=2, rpm=200, range=130, spread=3.2, bloom=0.32, mag=7, reload=2.9)),
    W("navy_colt", 1, "secondary", 2, 1, 300, dict(damage=20, pen=1, rpm=120, range=70, spread=3.2, bloom=0.65, mag=6, reload=5)),
    W("colt_python", 2, "secondary", 2, 1, 900, dict(damage=38, pen=2, rpm=150, range=110, spread=1.7, bloom=0.5, mag=6, reload=3)),
    W("springfield_xd", 3, "secondary", 2, 1, 1100, dict(damage=22, pen=1, rpm=360, range=100, spread=1.1, bloom=0.26, mag=16, reload=1.5)),
    W("desert_eagle", 3, "secondary", 2, 1, 1700, dict(damage=46, pen=2, rpm=180, range=120, spread=1.9, bloom=0.55, mag=7, reload=2.2)),
    W("knife", 1, "melee", 1, 2, 120, dict(damage=35, pen=1, rpm=90, range=4, spread=0, bloom=0, mag=0, reload=0, melee=True)),
]

armors = [
    A("helm_cvc", 1, "helmet", 2, 2, 250, 1, 5),
    A("helm_wz2005", 2, "helmet", 2, 2, 700, 2, 10),
    A("helm_k63", 3, "helmet", 2, 2, 1600, 3, 15),
    A("helm_altyn", 3, "helmet", 2, 2, 2400, 3, 20),
    A("helm_vipr", 4, "helmet", 2, 2, 3600, 3, 30),
    A("mask_gp5", 1, "mask", 2, 2, 180, 0, 0),
    A("headset", 2, "headset", 2, 1, 420, 0, 0),
    A("nvg_quad", 4, "nvg", 2, 1, 5200, 0, 0),
    A("vest_flak", 1, "vest", 3, 3, 350, 1, 10, (3, 2)),
    A("vest_lowpoly", 1, "vest", 3, 3, 300, 0, 0, (4, 3)),
    A("gear_set", 1, "vest", 3, 2, 260, 0, 0, (4, 2)),
    A("vest_light_set", 2, "vest", 3, 3, 800, 0, 0, (5, 3)),
    A("vest_armor", 2, "vest", 3, 3, 1400, 2, 20, (3, 2)),
    A("vest_carrier", 3, "vest", 3, 4, 2600, 3, 30, (4, 3)),
    A("vest_carrier_meta", 4, "vest", 3, 4, 4200, 3, 40, (5, 3)),
    A("pack_lowpoly", 1, "backpack", 3, 3, 400, 0, 0, (4, 4)),
    A("pack_soviet", 2, "backpack", 4, 4, 1200, 0, 0, (5, 5)),
    A("pack_tactical", 3, "backpack", 4, 5, 2900, 0, 0, (5, 6)),
    A("vest_ac1", 1, "vest", 2, 3, 400, 1, 0, (2, 3)),
    A("pack_sackvav", 1, "backpack", 2, 3, 350, 0, 0, (4, 4)),
    A("pack_lastbarare", 2, "backpack", 3, 3, 1400, 0, 0, (5, 5)),
    A("pack_bargningsok", 3, "backpack", 3, 4, 4200, 0, 0, (5, 6)),
    A("rig_selkrans", 1, "vest", 2, 3, 500, 0, 0, (2, 4)),
    A("rig_plattbarare", 2, "vest", 3, 3, 2600, 3, 0, (3, 5)),
]

ammos = [
    AM("ammo_pistol", 1, 3, 60, 1), AM("ammo_magnum", 2, 8, 30, 2), AM("ammo_rifle", 2, 6, 60, 2),
    AM("ammo_9x39", 3, 12, 40, 2), AM("ammo_12ga", 1, 5, 20, 1), AM("ammo_792", 1, 7, 20, 2),
    AM("ammo_t1", 1, 2, 60, 1),
]

meds = [
    dict(id="bandage", cat="med", tier=1, value=60, heal=15),
    dict(id="medkit_field", cat="med", tier=2, value=420, heal=45),
    dict(id="ration_can", cat="med", tier=1, value=90, heal=20),
    dict(id="ration", cat="med", tier=1, value=80, heal=25),
]


def wpow(d):
    pellets = d.get("pellets", 1)
    rps = d["rpm"] / 60.0
    shot = d["damage"] * pellets            # skada per avfyrning (alla pellets)
    mag = max(1, d["mag"])
    reload = d.get("reload", 2.2)
    burst = shot * rps
    sust = shot * mag / ((mag / rps) + reload)
    dps = 0.35 * burst + 0.65 * sust
    # PELLETS: spridningen AR vapnet for hagel - straffa konen per pellet, inte som helhet
    spread_eff = d["spread"] / (pellets ** 0.75)
    acc = 1.0 / (1.0 + 0.30 * spread_eff + 0.80 * d["bloom"])
    rng = 1.0 + 0.30 * math.log(max(40.0, d["range"]) / 150.0) / math.log(4.0)
    pen = 1.0 + 0.22 * (d.get("pen", 1) - 1)
    sup = 1.12 if d.get("suppressed") else 1.0
    alpha = 1.0 + 0.60 * min(1.0, shot / 100.0)   # engangsdodlighet mot 100 HP
    return dps * acc * rng * pen * sup * alpha


# Nyttovarde for foremal vars varde INTE ar ballistiskt (optik/ljud/filter).
# EN dokumenterad ratt per foremal - ersatter TVA handsatta tal (value+tier).
UTIL = {"nvg_quad": 46.0, "headset": 6.0, "mask_gp5": 2.0, "suit_jumpsuit": 1.0}

def apow(d):
    ac = d.get("ac", 0) or 0
    hp = d.get("hp", 0) or 0
    cont = d.get("cont")
    carea = (cont[0] * cont[1]) if cont else 0
    return 1.0 + 3.2 * (ac ** 1.6) + 0.55 * hp + 0.85 * carea + UTIL.get(d["id"], 0.0)


def ampow(d):
    return float(d["pen"])


def mpow(d):
    return float(d["heal"])


def fit(rows, powfn):
    xs = [math.log(powfn(r)) for r in rows]
    ys = [math.log(r["value"]) for r in rows]
    n = len(xs)
    mx = sum(xs) / n
    my = sum(ys) / n
    sxy = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    sxx = sum((x - mx) ** 2 for x in xs)
    e = sxy / sxx
    lk = my - e * mx
    pred = [lk + e * x for x in xs]
    ssr = sum((y - p) ** 2 for y, p in zip(ys, pred))
    sst = sum((y - my) ** 2 for y in ys)
    return math.exp(lk), e, 1 - ssr / sst


NL = chr(10)
out = []


def block(name, rows, powfn):
    k, e, r2 = fit(rows, powfn)
    out.append("")
    out.append("=== %s  (n=%d) ===" % (name, len(rows)))
    out.append("value = %.5f * power^%.5f      R2(log) = %.4f" % (k, e, r2))
    out.append("%-22s %9s %9s %9s %8s" % ("id", "power", "handsatt", "formel", "diff%"))
    worst = 0.0
    for r in sorted(rows, key=lambda z: z["value"]):
        p = powfn(r)
        v = k * p ** e
        dv = 100.0 * (v - r["value"]) / r["value"]
        worst = max(worst, abs(dv))
        out.append("%-22s %9.2f %9.0f %9.0f %+8.1f" % (r["id"], p, r["value"], v, dv))
    out.append("storst avvikelse: %.1f %%" % worst)
    return k, e, r2


guns = [w for w in weapons if not w.get("melee")]
melee = [w for w in weapons if w.get("melee")]
helmets = [a for a in armors if a["slot"] in ("helmet", "mask", "headset", "nvg")]
vests = [a for a in armors if a["slot"] == "vest"]
packs = [a for a in armors if a["slot"] == "backpack"]

block("SKJUTVAPEN", guns, wpow)
block("HJALM/HUVUD", helmets, apow)
block("VASTAR", vests, apow)
block("RYGGSACKAR", packs, apow)
out.append("")
out.append("NARSTRID (n=%d): egen ankare, for fa for regression - satts sa knife = 120." % len(melee))
for m in melee:
    out.append("  %-20s power=%.2f handsatt=%d" % (m["id"], wpow(m), m["value"]))
block("MED", meds, mpow)
block("AMMO (per patron)", ammos, ampow)

txt = "\n".join(out)
with open("calibration_report.txt", "w", encoding="utf-8") as f:
    f.write(txt)
print(txt)


# =====================================================================
# AMMO harleds ur vapnen som anvander den (inte ur pen ensam):
# ammo-varde = f(medelpower hos de vapen som skjuter den)
# =====================================================================
AMMO_OF = {
    "kar98k": "ammo_792", "akm": "ammo_rifle", "colt_723_727": "ammo_rifle", "ak74m": "ammo_rifle",
    "aks74": "ammo_rifle", "colt_727": "ammo_rifle", "slr_ar15": "ammo_rifle", "honey_badger": "ammo_rifle",
    "a9_91": "ammo_9x39", "as_val": "ammo_9x39", "vss": "ammo_9x39", "vsk94": "ammo_9x39",
    "mp5": "ammo_pistol", "sr2m": "ammo_pistol", "winchester_sawn": "ammo_12ga", "spas12": "ammo_12ga",
    "benelli_m4": "ammo_12ga", "xm1014": "ammo_12ga", "navy_colt": "ammo_pistol",
    "colt_python": "ammo_magnum", "springfield_xd": "ammo_pistol", "desert_eagle": "ammo_magnum",
}
byammo = {}
for g in guns:
    a = AMMO_OF.get(g["id"])
    if a:
        byammo.setdefault(a, []).append(wpow(g))
for a in ammos:
    ps = byammo.get(a["id"])
    a["wpow"] = (sum(ps) / len(ps)) if ps else 90.0   # ammo_t1 = generisk startammo

def ampow2(d):
    return d["wpow"]

block("AMMO (harledd ur vapenpower)", ammos, ampow2)

# =====================================================================
# TIER ur VARDE. En enda tabell - raritetsfarg, saljfaktor och utbudsband
# blir darmed samma tal. Trosklarna valda sa fordelningen liknar den
# handsatta (ungefar 1/3 T1, 1/3 T2, 1/4 T3, resten T4).
# =====================================================================
TIER_MIN = [0, 600, 1800, 3600]
def tier_of(v):
    t = 1
    for i, lo in enumerate(TIER_MIN):
        if v >= lo:
            t = i + 1
    return t

K = {}
for nm, rows, fn in (("gun", guns, wpow), ("helmet", helmets, apow), ("vest", vests, apow),
                     ("pack", packs, apow), ("med", meds, mpow), ("ammo", ammos, ampow2)):
    k, e, r2 = fit(rows, fn)
    K[nm] = (k, e, r2)

out.append("")
out.append("=== TIER-FLYTT (handsatt -> formel) ===")
out.append("%-22s %-8s %9s %9s   %s" % ("id", "klass", "handsatt", "formel", "tier hand->formel"))
moved = 0
allrows = ([(g, "gun", wpow) for g in guns] + [(a, "helmet", apow) for a in helmets] +
           [(a, "vest", apow) for a in vests] + [(a, "pack", apow) for a in packs] +
           [(m, "med", mpow) for m in meds] + [(a, "ammo", ampow2) for a in ammos])
for r, nm, fn in allrows:
    k, e, _ = K[nm]
    v = round(k * fn(r) ** e)
    t = tier_of(v)
    flag = "" if t == r["tier"] else "   <== FLYTTAR"
    if t != r["tier"]:
        moved += 1
    out.append("%-22s %-8s %9d %9d   %d -> %d%s" % (r["id"], nm, r["value"], v, r["tier"], t, flag))
out.append("tier andrad for %d av %d foremal" % (moved, len(allrows)))

out.append("")
out.append("=== LUA-KONSTANTER (klistras in i ValueModel.CAL) ===")
for nm in ("gun", "helmet", "vest", "pack", "med", "ammo"):
    k, e, r2 = K[nm]
    out.append("	%-8s = { k = %.4f, e = %.4f },  -- R2(log) %.3f, n=%d" % (
        nm, k, e, r2, len({"gun": len(guns), "helmet": len(helmets), "vest": len(vests),
                           "pack": len(packs), "med": len(meds), "ammo": len(ammos)}[nm] * [0]) or
        {"gun": len(guns), "helmet": len(helmets), "vest": len(vests),
         "pack": len(packs), "med": len(meds), "ammo": len(ammos)}[nm]))

txt2 = NL.join(out)
with open("calibration_report.txt", "w", encoding="utf-8") as f:
    f.write(txt2)
print(NL.join(out[out.index("=== TIER-FLYTT (handsatt -> formel) ===") - 1:]))
