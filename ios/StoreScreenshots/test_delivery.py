"""Synthetic delivery plans and actual PNG files. No simulator or release assets required."""
import io
import json
import shutil
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory

import delivery
from source_library import DEVICES, GALLERY, LANGUAGES, checksum, read_json, write_json, write_text
from test_source_library import png


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.base, self.out = delivery.locations(self.root, '1.16')
        self.template = self.base / 'template'
        self.raw = self.root / GALLERY / 'raw/1.16'
        self.manifest = self.base / 'screenshots/manifest.json'
        self.plan = []
        self.receipts = {}
        self.sources = {}
        for locale in LANGUAGES:
            for device, group, slot in [('iphone', 'iphone-medium', 1), ('ipad', 'ipad-portrait', 1),
                                        ('duo', 'duo-outer', 1), ('duo', 'duo-inner', 2)]:
                scene = f'R{slot:02d}'
                key = f'{scene}-{DEVICES[group]}-{locale}-light'
                name = f'screenshots/{locale}/{device}/{slot:02d}.png'
                raw = self.raw / locale / group / 'light' / (scene + '.png')
                for path in (raw, self.base / name, self.template / 'assets' / (key + '.png')):
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(png())
                self.receipts[key] = dict(id=key, scene=scene, language=locale, group=group,
                                          appearance='light', libraryVersion='1.16', sha256=checksum(raw),
                                          rawPath=str(raw.relative_to(self.root / GALLERY)))
                self.sources[key] = dict(rawFile=str(raw.relative_to(self.root)), sha256=checksum(raw),
                                         assetSHA256=checksum(raw))
                self.plan.append(dict(file=name, lang=locale, n=slot, ids=[key], dims=[1, 1]))
        write_json(self.raw / 'capture-manifest.json', self.receipts)
        write_json(self.template / 'sources.json', self.sources)
        self.save_plan()

    def save_plan(self):
        write_text(self.template / 'layouts.js', 'const layouts=' + json.dumps(self.plan) + ';\n')

    def check(self, draft=False):
        with redirect_stdout(io.StringIO()):
            return delivery.check(self.root, '1.16', draft)

    def promote(self):
        issues = self.check(draft=True)
        self.assertFalse(self.manifest.exists())
        shutil.copyfile(self.out / 'screenshots/manifest.json', self.manifest)
        return issues

    def test_complete_plan_and_draft_do_not_replace_a_reviewed_manifest(self):
        self.assertEqual(self.promote(), [])
        snapshot = self.manifest.read_bytes()
        self.assertEqual(self.check(), [])
        self.assertEqual(self.check(draft=True), [])
        self.assertEqual(snapshot, self.manifest.read_bytes())
        self.assertEqual((self.out / 'index.html').read_text().count('<img '), 12)

    def test_identical_pixels_retain_each_use_without_copying_or_deleting(self):
        index = delivery.catalogue(self.root)
        self.assertEqual(len(index['shared']), 1)
        self.assertEqual(len(next(iter(index['shared'].values()))), 12)
        self.assertEqual(len(index['assets']), 12)

    def test_missing_all_duo_even_when_originals_exist_and_plan_omits_them(self):
        self.plan = [p for p in self.plan if '/duo/' not in p['file']]
        self.save_plan()
        self.promote()
        issues = self.check()
        self.assertEqual(len(issues), 3)
        for lang in LANGUAGES:
            self.assertIn(lang + ' 缺少 Duo 外屏、Duo 内屏', '\n'.join(issues))

    def test_missing_single_pose_reports_the_planned_scene(self):
        self.promote()
        (self.base / 'screenshots/en/duo/02.png').unlink()
        issues = self.check()
        self.assertEqual(len(issues), 2)
        self.assertIn('en/duo/02.png · R02-I-en-light', issues[0])
        self.assertIn('en 缺少 Duo 内屏', issues[1])

    def test_wrong_pose_cannot_be_supplied_by_renaming_a_file(self):
        self.promote()
        self.plan[-1]['ids'] = self.plan[-2]['ids']
        self.save_plan()
        self.assertIn('en 缺少 Duo 内屏', '\n'.join(self.check(draft=True)))

    def test_stale_digest_invalidates_the_source_even_if_the_render_is_unchanged(self):
        self.promote()
        raw = self.sources['R02-I-en-light']['rawFile']
        (self.root / raw).write_bytes(png() + b'changed')
        self.assertIn('R02-I-en-light 未找到', '\n'.join(self.check()))

    def test_order_output_and_version_are_independent_checks(self):
        self.promote()
        doc = read_json(self.manifest)
        doc['version'] = '1.15'
        doc['slots'].reverse()
        doc['slots'][0]['outputSHA256'] = 'wrong'
        write_json(self.manifest, doc)
        problems = '\n'.join(self.check())
        for message in ('版本不符', '顺序', 'outputSHA256'):
            self.assertIn(message, problems)

    def test_unknown_and_duplicate_paths_rejected(self):
        for name in ('../elsewhere.png', 'screenshots/zh-Hans/iphone/01.png'):
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.plan[-1]['file'] = name
                self.save_plan()
                self.check()
