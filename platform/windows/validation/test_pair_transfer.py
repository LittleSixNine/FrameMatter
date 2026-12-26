"""Run with python3 on macOS. Exercise the unmodified Swift CLI in a disposable home."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from urllib.parse import unquote, urlsplit
from uuid import uuid4

SCRIPT = Path(__file__).resolve().parents[1] / "PairTransfer.swift"


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, ensure_ascii=False))


def edit(root, pair):
    digest = hashlib.sha256(str(pair).encode()).hexdigest()[:16]
    name = pair.name
    tail = "-" + digest + ".spektra.json"
    while len((name + tail).encode()) > 255:
        name = name[:-1]
    return root / (name + tail)


def grade(contrast):
    return dict(schemaVersion=3, adjustments=dict(contrast=contrast), source=dict(path="local"),
                params=dict(diffusion=dict(scale=1.75), doubleExposure=dict(path="third"),
                            agingTextures=dict(flip=2), lightLeaks=dict(wideFlip=1, wideDirection=3)))


class Exchange(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.exe = Path(tmp.name) / "transfer"
        subprocess.run(["swiftc", str(SCRIPT), "-o", str(cls.exe)], check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.env = dict(os.environ, CFFIXED_USER_HOME=str(self.home))
        support = self.home / "Library/Application Support"
        check = 'import Foundation; print(FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].path)'
        actual = subprocess.check_output(["swift", "-e", check], env=self.env, text=True)
        self.assertEqual(Path(actual.strip()).resolve(), support, "Foundation home was not isolated")
        support = Path(actual.strip())
        self.home = support.parents[1]
        self.new = support / "FrameMatter/Sidecars"
        self.old = support / "SpektraLab/Sidecars"
        self.project = self.new.parent / "Projects" / str(uuid4()).upper()
        self.photos = self.home / "测试 照片"
        self.photos.mkdir()
        for name in ("A.jpg", "B.jpg"):
            (self.photos / name).write_bytes(b"untouched")
        self.pair = dict(folder="/test", schemaVersion=1, turned=True, spacingMM=1.35,
                         left=dict(path="/test/A.jpg", placement=dict(x=.25), meteredEV=1,
                                   geometry=dict(crop=dict(x=.1, y=.2, width=.7, height=.6)),
                                   decode=dict(manualInput=dict(balance=dict(warmth=-7, tint=5)))),
                         right=dict(path=r"D:\test\B.jpg", exposureEV=-.3))

    def cli(self, *args, fail=False):
        run = subprocess.run([self.exe, *args], text=True, capture_output=True, env=self.env)
        self.assertEqual(run.returncode != 0, fail, run.stderr)
        if not fail:
            return Path(run.stdout.strip()), run.stderr

    def pack(self, src, *args):
        out = self.home / (str(uuid4()) + ".spektrapair")
        dest, warnings = self.cli("pack", src, out, *args)
        self.assertEqual(dest, out)
        return json.loads(out.read_text()), warnings

    def test_project_owns_grade_even_when_names_collide(self):
        src = self.project / "Pairs/双格.spektrapair"
        write(src, self.pair)
        write(edit(self.new, src), grade(1))
        write(edit(self.old, src), grade(2))
        data, warnings = self.pack(src)
        self.assertNotIn("frameMatterSettings", data)
        self.assertTrue(warnings)
        write(self.project / "Edits" / (src.name + ".spektra.json"), grade(3))
        self.assertEqual(self.pack(src)[0]["frameMatterSettings"]["adjustments"]["contrast"], 3)
        self.assertEqual(self.pack(src, self.old)[0]["frameMatterSettings"]["adjustments"]["contrast"], 2)

    def test_legacy_migration_requires_identical_pair(self):
        old = self.old / "Pairs/old.spektrapair"
        new = self.new / "Pairs" / old.name
        write(old, self.pair)
        write(edit(self.old, old), grade(12))
        write(new, self.pair)
        for src in (old, new):
            self.assertEqual(self.pack(src)[0]["frameMatterSettings"]["adjustments"]["contrast"], 12)
        write(new, dict(self.pair, turned=False))
        self.assertNotIn("frameMatterSettings", self.pack(new)[0])
        write(edit(self.new, new), grade(18))
        self.assertEqual(self.pack(new)[0]["frameMatterSettings"]["adjustments"]["contrast"], 18)
        self.assertEqual(self.pack(old)[0]["frameMatterSettings"]["adjustments"]["contrast"], 12)

    def test_bounded_and_project_keys(self):
        name = "片" * 79 + ".spektrapair"
        for root in [self.new, self.project]:
            src = root / "Pairs" / name
            write(src, self.pair)
            key = edit(root / "Edits", Path("/") / name) if root == self.project else edit(root, src)
            write(key, grade(9))
            self.assertEqual(self.pack(src)[0]["frameMatterSettings"]["adjustments"]["contrast"], 9)

    def test_round_trip_and_new_project(self):
        src = self.new / "Pairs/film.spektrapair"
        write(src, self.pair)
        write(edit(self.new, src), grade(18))
        data, warnings = self.pack(src)
        self.assertFalse(warnings)
        self.assertNotIn("meteredEV", data["left"])
        self.assertEqual(data["left"]["decode"]["manualInput"]["warmth"], -7)
        s = data["frameMatterSettings"]
        self.assertNotIn("source", s)
        self.assertNotIn("doubleExposure", s["params"])
        self.assertEqual(s["params"]["lightLeaks"]["wideDirection"], "bottom")
        s["params"]["diffusion"]["spatialScale"] = 2.25
        s["decode"] = dict(inputBalance={}, manualInput=dict(tint=-8))
        s["adjustments"]["contrast"] = -17
        data["left"]["decode"]["manualInput"]["warmth"] = 11
        packet = self.home / "fromwin.spektrapair"
        write(packet, data)
        for store, flags in [(self.new, []), (self.old, [self.old]), (None, ["--new-project", "回传"])]:
            dest, warnings = self.cli("unpack", packet, self.photos, *flags)
            self.assertFalse(warnings)
            if store:
                self.assertEqual(dest.parent, store / "Pairs")
                record = edit(store, dest)
            else:
                root = dest.parent.parent
                self.assertEqual(root.parent, self.project.parent)
                manifest = json.loads((root / "project.json").read_text())
                self.assertEqual(manifest["id"], root.name)
                self.assertEqual(manifest["recorded"], manifest["files"])
                self.assertEqual(unquote(urlsplit(manifest["files"][0]).path), str(dest))
                record = root / "Edits" / (dest.name + ".spektra.json")
            actual = json.loads(dest.read_text())
            self.assertEqual(actual["left"]["geometry"], self.pair["left"]["geometry"])
            self.assertEqual(actual["left"]["decode"]["manualInput"]["balance"]["warmth"], 11)
            self.assertEqual(actual["right"]["path"], str(self.photos / "B.jpg"))
            restored = json.loads(record.read_text())
            self.assertEqual(restored["params"]["lightLeaks"], dict(wideDirection=3, wideFlip=1))
            self.assertEqual(restored["params"]["agingTextures"]["flip"], 2)
            self.assertEqual(restored["params"]["diffusion"]["scale"], 2.25)
            self.assertEqual(restored["decode"]["inputBalance"], dict(warmth=0, tint=0))
            self.assertEqual(restored["decode"]["manualInput"]["balance"]["tint"], -8)
            self.assertEqual(self.pack(dest)[0]["frameMatterSettings"]["adjustments"]["contrast"], -17)
        self.assertEqual(json.loads(src.read_text()), self.pair)
        self.assertEqual(json.loads(edit(self.new, src).read_text()), grade(18))

    def test_split_tone_wheel_and_sampled_color(self):
        src = self.new / "Pairs/colour.spektrapair"
        point = dict(sample=[.75, .25, .5], hueWidth=36, saturationWidth=47, lightnessWidth=28,
                     shift=dict(hue=12, saturation=16, lightness=-9))
        a = dict(shadowBalance=dict(warmth=-24, tint=7), highlightBalance=dict(warmth=13, tint=-6),
                 colorBalanceAmount=63, pointColor=point)
        self.pair["left"]["adjustments"] = a
        write(src, self.pair)
        write(edit(self.new, src), dict(grade(0), adjustments=a))
        packet, _ = self.pack(src)
        for obj in (packet["left"], packet["frameMatterSettings"]):
            adj = obj["adjustments"]
            self.assertEqual([adj[k] for k in ("shadowTemp", "shadowTint", "highlightTemp", "highlightTint",
                                              "wheelStrength")], [-24, 7, 13, -6, 63])
            self.assertAlmostEqual(adj["pointColor"]["h"], 11 / 12)
            for k in ("shadowBalance", "highlightBalance", "colorBalanceAmount"):
                del adj[k]
            adj["highlightTemp"] = 21
            adj["wheelStrength"] = 74
        incoming = self.home / "windows.spektrapair"
        write(incoming, packet)
        returned, _ = self.cli("unpack", incoming, self.photos)
        for obj in (json.loads(returned.read_text())["left"], json.loads(edit(self.new, returned).read_text())):
            adj = obj["adjustments"]
            self.assertEqual(adj["shadowBalance"], a["shadowBalance"])
            self.assertEqual(adj["highlightBalance"], dict(warmth=21, tint=-6))
            self.assertEqual(adj["colorBalanceAmount"], 74)
            self.assertEqual(adj["pointColor"], point)

    def test_explicit_store_missing_and_invalid_records(self):
        src = self.home / "elsewhere.spektrapair"
        write(src, self.pair)
        write(edit(self.new, src), grade(6))
        self.assertNotIn("frameMatterSettings", self.pack(src, self.old)[0])
        write(edit(self.old, src), grade(4))
        edit(self.new, src).write_text("{")
        self.cli("pack", src, self.home / "out.spektrapair", fail=True)
        self.assertFalse((self.home / "out.spektrapair").exists())

    def test_errors_never_overwrite_or_publish_orphans(self):
        src = self.home / "input.spektrapair"
        write(src, self.pair)
        self.cli("pack", src, src, fail=True)
        self.assertEqual(json.loads(src.read_text()), self.pair)
        for bad in (dict(right=dict(path="/other/a.jpg")), dict(right=dict(path="absent.jpg")),
                    dict(frameMatterSettings=[]), dict(schemaVersion=2)):
            write(src, dict(self.pair, **bad))
            self.cli("unpack", src, self.photos, fail=True)
            self.cli("unpack", src, self.photos, "--new-project", "Test", fail=True)
        write(src, dict(self.pair, frameMatterSettings=dict(schemaVersion=3, params={})))
        self.cli("unpack", src, self.photos, "--new-project", "Test", fail=True)
        self.assertFalse(self.new.parent.exists())
        for path in self.photos.iterdir():
            self.assertEqual(path.read_bytes(), b"untouched")


if __name__ == "__main__":
    unittest.main()
