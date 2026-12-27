import json
import struct
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import zlib

import export
import source_library as library


def png():
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    header = struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', zlib.compress(b'\0\xff\x80\x40')) + chunk(b'IEND', b'')


class SourceLibraryTests(unittest.TestCase):
    def setUp(self):
        work = TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.base = self.root / library.GALLERY
        self.image = self.base / 'raw/1.9/real.png'
        self.image.parent.mkdir(parents=True)
        self.image.write_bytes(png())
        self.digest = library.checksum(self.image)

    def test_historical_snapshot_only_recognizes_matching_bytes_and_never_approves_delivery(self):
        snapshot = self.root / 'build/Release/media-library/history-1.9.json'
        asset = dict(path=str(self.image.relative_to(self.root)), sha256=self.digest,
                     uses=[dict(id='old', scene='R01', receipt='outdated.json', consumers=[])])
        library.write_json(snapshot, dict(assets=[asset]))
        result = library.catalogue(self.root)
        self.assertEqual(result['assets'][0]['kind'], 'historical')
        self.assertIsNone(result['assets'][0]['uses'][0]['receipt'])
        self.assertEqual(result['audit']['unreferenced'], [])
        self.image.write_bytes(png() + b'updated')
        self.assertEqual(library.catalogue(self.root)['audit']['unreferenced'], [dict(path=asset['path'])])

    def test_new_edition_and_current_scene_catalogue(self):
        self.assertTrue(export.versioned_capture('R15', '1.16'))
        self.assertTrue(export.versioned_capture('R05', '1.17'))
        self.assertFalse(export.versioned_capture('R05', '1.14'))
        self.assertEqual(library.capture_group(dict(group='ipad-13', orientation='landscape')), 'ipad-landscape')
        scenes = {key for group in library.SCENES.values() for key in group}
        self.assertFalse(set(export.SCENES + export.IPHONE_WEBSITE_SCENES + export.SOCIAL_SCENES) - scenes)

    def test_shared_uses_and_version_receipt_require_id_path_and_digest(self):
        rows = [dict(id=key, file='raw/1.9/real.png', scene='R04', origin='1.9',
                     device=key, language='en', appearance='light', consumers=['website']) for key in ('L', 'P', 'O', 'I')]
        library.write_json(self.base / 'sources.json', {'items': rows})
        total = self.base / 'raw/manifest.json'
        version = self.image.parent / 'capture-manifest.json'
        exact = dict(id='L', rawPath='raw/1.9/real.png', sha256=self.digest)
        library.write_json(total, {'L': exact, 'P': exact, 'O': dict(exact, id='O', rawPath='raw/old.png'),
                                   'I': dict(exact, id='I', sha256='bad')})
        library.write_json(version, {'O': dict(exact, id='O')})
        result = library.catalogue(self.root)
        asset, = result['assets']
        by_id = {use['id']: use for use in asset['uses']}
        self.assertEqual(len(by_id), 4)
        self.assertEqual(by_id['P']['captureID'], 'L')
        self.assertEqual(by_id['O']['receipt'], str(version.relative_to(self.root)))
        self.assertEqual([row['id'] for row in result['audit']['missingReceipts']], ['I'])
        self.assertEqual([row['id'] for row in result['audit']['totalDifferences']], ['O', 'I'])

    def test_capture_registers_original_and_rebuild_excludes_derivatives(self):
        library.write_json(self.base / 'sources.json', {'items': []})
        path = self.root / 'build/Release/1.13-screenshots'
        for derivative in (path / 'marketing/layout.png', self.root / 'build/PageShots/frame.png',
                           self.root / 'build/Work/derived/frame.png', self.root / 'build/Work/derived/cut.mp4'):
            derivative.parent.mkdir(parents=True, exist_ok=True)
            derivative.write_bytes(png())
        gate = self.root / 'runner/tmp/Moonread-StoreScreenshots'
        app = self.root / 'app'
        gate.mkdir(parents=True)
        item = dict(id='R01-iphone-medium-en-light', scene='R01', group='iphone-medium', language='en',
                    appearance='light', systemAppearance='light', orientation='portrait', storefront='USA',
                    appPalette='apricot-light', readerPalette='apricot-light', readerTextureEnabled=True)
        library.write_json(app / 'tmp/StoreScreenshots-fixture.json',
                           dict(item, pendingCount=0, unsupportedCount=0, libraryCount=1, fixtureVersion=1))
        state = self.root / 'build/StoreScreenshots'
        library.write_json(state / 'session.json', dict(device='sim', model='iPhone', runtime='iOS',
                           version='1.13', plan=[item], source_commit='synthetic', source_dirty=False, source_diff_sha256='synthetic'))
        request = gate / 'request.json'
        library.write_json(request, dict(kind='setup', capture=item, token='setup'))

        def simulator(*args):
            if 'get_app_container' in args:
                return str(app if 'dev.moonread.Moonread' in args else gate.parents[1])
            if 'screenshot' in args:
                Path(args[-1]).write_bytes(png())
            return ''

        def next_request(_seconds):
            if (gate / 'ack').read_text() == 'setup':
                library.write_json(request, dict(kind='photo', capture=item, token='photo'))
            else:
                (state / 'stop').touch()

        with patch.object(export, 'run', simulator), patch.object(export.time, 'sleep', next_request), patch.dict(
                export.DIMENSIONS, {'iphone-medium': (1, 1)}):
            export.capture(self.root)

        self.assertEqual((gate / 'ack').read_text(), 'photo')
        self.assertEqual([row['id'] for row in library.read_json(path / 'raw/manifest.json').values()], [item['id']])
        index = self.base / 'library.json'
        html = self.base / 'index.html'
        asset, = json.loads(index.read_text())['assets']
        self.assertEqual(asset['uses'][0]['review'], 'pending-visual-review')
        self.assertEqual(asset['uses'][0]['id'], item['id'])
        self.assertEqual(asset['sha256'], library.checksum(self.root / asset['path']))
        before = [(file.read_bytes(), file.stat().st_mtime_ns) for file in (index, html)]
        library.rebuild(self.root)
        self.assertEqual([(file.read_bytes(), file.stat().st_mtime_ns) for file in (index, html)], before)

    def test_recording_requires_matching_log_and_archive_survives_original_cleanup(self):
        library.write_json(self.base / 'sources.json', {'items': []})
        video = self.root / 'build/selected.mp4'
        log = self.root / 'build/selected.log'
        video.write_bytes(b'\0\0\0\x0cftypisom')
        args = SimpleNamespace(id='chosen', scene='curl', label='验收', version='1.13', device='iPhone',
                               file=video, receipt=log, language=None, appearance=None)
        log.write_text('Recording completed.\nWrote video to: other.mp4\n')
        with self.assertRaisesRegex(ValueError, 'does not confirm'):
            library.archive_recording(self.root, args)
        log.write_text(f'Recording completed.\nWrote video to: {video}\n')
        folder = library.archive_recording(self.root, args)
        copy = folder / 'original.mp4'
        modified = copy.stat().st_mtime_ns
        self.assertEqual(library.archive_recording(self.root, args), folder)
        self.assertEqual(copy.stat().st_mtime_ns, modified)
        video.write_bytes(video.read_bytes() + b'changed')
        with self.assertRaisesRegex(ValueError, 'already holds'):
            library.archive_recording(self.root, args)
        video.unlink()
        log.unlink()
        asset, = library.catalogue(self.root)['assets']
        self.assertEqual(asset['sha256'], library.checksum(copy))
        copy.write_bytes(copy.read_bytes() + b'changed')
        result = library.catalogue(self.root)
        self.assertEqual(result['assets'], [])
        self.assertEqual(len(result['audit']['pendingRecordings']), 1)


if __name__ == '__main__':
    unittest.main()
