"""Scheme pre/post action: capture/export only; builds remain owned by xcodebuild."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import time
import zlib

import source_library


def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.PIPE, timeout=120).strip()


def opaque_pixels(source, target, display_oriented=False):
    """Unfilter native 8-bit PNG pixels; test RGB and strip alpha losslessly.

    Preserve color-profile chunks and native dimensions. No third-party image
    package, resampling, or JPEG round-trip is involved.
    """
    image = source.read_bytes()
    chunks, offset = [], 8
    while offset < len(image):
        count = struct.unpack_from('>I', image, offset)[0]
        kind = image[offset + 4:offset + 8]
        chunks.append((kind, image[offset + 8:offset + 8 + count]))
        offset += count + 12
    header = chunks[0][1]
    width, height, depth, color, compression, filtering, interlace = struct.unpack('>IIBBBBB', header)
    if depth != 8 or color not in (2, 6) or interlace != 0:
        raise ValueError('Expected a native 8-bit RGB/RGBA screenshot')
    channels = 4 if color == 6 else 3
    stride = width * channels
    data = zlib.decompress(b''.join(value for kind, value in chunks if kind == b'IDAT'))
    previous = bytearray(stride)
    rgb_rows, total = [], 0
    for y in range(height):
        start = y * (stride + 1)
        method = data[start]
        row = bytearray(data[start + 1:start + 1 + stride])
        for x in range(stride):
            left = row[x - channels] if x >= channels else 0
            above = previous[x]
            upper_left = previous[x - channels] if x >= channels else 0
            if method == 1:
                predictor = left
            elif method == 2:
                predictor = above
            elif method == 3:
                predictor = (left + above) // 2
            elif method == 4:
                estimate = left + above - upper_left
                distances = (abs(estimate - left), abs(estimate - above), abs(estimate - upper_left))
                predictor = (left, above, upper_left)[distances.index(min(distances))]
            elif method == 0:
                predictor = 0
            else:
                raise ValueError('Invalid PNG filter')
            row[x] = (row[x] + predictor) & 255
        rgb = bytearray(width * 3)
        for channel in range(3):
            rgb[channel::3] = row[channel::channels]
        total += sum(rgb)
        rgb_rows.append(b'\0' + rgb)
        previous = row
    if total <= width * height * 3 * 255 * .001:
        return False

    def chunk(kind, value):
        return struct.pack('>I', len(value)) + kind + value + struct.pack('>I', zlib.crc32(kind + value))

    output = bytearray(image[:8])
    wrote_pixels = False
    for kind, value in chunks:
        # simctl supplies pixels in display orientation. Page shots must not be
        # rotated a second time by viewers honoring an EXIF orientation tag.
        if display_oriented and kind == b'eXIf':
            continue
        if kind == b'IHDR':
            value = struct.pack('>IIBBBBB', width, height, 8, 2, compression, filtering, interlace)
        elif kind == b'IDAT':
            if wrote_pixels:
                continue
            value = zlib.compress(b''.join(rgb_rows))
            wrote_pixels = True
        output += chunk(kind, value)
    target.write_bytes(output)
    return True


DIMENSIONS = {'iphone-medium': (1206, 2622), 'ipad-13': (2064, 2752),
              'ipad-portrait': (2064, 2752), 'ipad-landscape': (2752, 2064),
              'duo-outer': (1398, 2034), 'duo-inner': (2853, 2007)}
SCENES = [f'R{i:02}' for i in range(1, 14)] + ['R15', 'R16', 'R17', 'R19', 'R20', 'R21', 'R22']
SOCIAL_SCENES = ['listening-selection', 'jump-history']
METADATA_SCENES = ['M01', 'M02']
IPHONE_WEBSITE_SCENES = METADATA_SCENES + ['R29']
VERSIONED_GALLERY_SCENES = {
    '1.7': {'R10', *METADATA_SCENES},
    '1.8': {'R08', 'R10', 'R16', 'R17', 'R19'},
    '1.9': {'R05', 'R07', 'R10', 'R11', 'R16', 'R17', 'R20', 'R21', 'R22'},
    '1.10': {'R29'},
    '1.11': {'R15'},
    '1.12': {'R10', 'R21'},
    '1.14': {'R01', 'R02', 'R06', 'R08', 'R15'},
    '1.15': {'R02', 'R05', 'R07', 'R10', 'R11', 'R15', 'R17'},
}
PAGES = ['book-details', 'reader-settings', 'settings', 'library-home', 'reader']
LANGUAGES = source_library.LANGUAGES
GALLERY = source_library.GALLERY
LISTENING_DEVICES = source_library.DEVICES
LISTENING_CONSUMERS = ['website', 'store-02']


def versioned_capture(scene, version):
    # Preserve the paths of already published editions. New batches share one versioned gallery.
    return (tuple(map(int, version.split('.'))) >= (1, 16)
            or scene in VERSIONED_GALLERY_SCENES.get(version, ()))


def raw_path(item, version='1.6'):
    prefix = '1.6/' if item['scene'] == 'R15' and version == '1.6' else ''
    return f"raw/{prefix}{item['language']}/{item['group']}/{item['appearance']}/{item['scene']}.png"


def listening_id(group, language, appearance):
    return f'R15-{LISTENING_DEVICES[group]}-{language}-{appearance}'


def sync_sources(root):
    """Register the reviewed 1.6 uses. Paths are planned until the manifest has pixels."""
    path = root / GALLERY / 'sources.json'
    document = json.loads(path.read_text())
    items = document['items']
    if len({row['id'] for row in items}) != len(items):
        raise ValueError('sources.json has duplicate IDs')
    # The #230 store order is independent of the website uses and the file origin.
    slots = {'R01': 1, 'R12': 1, 'R13': 1, 'R14': 1, 'R08': 3, 'R03': 4,
             'R04': 5, 'R07': 6, 'R05': 7, 'R11': 8}
    for row in items:
        if (row['scene'] not in slots and row['scene'] not in ('R09', 'R10')
                or not any(use.startswith('store-') for use in row['consumers'])):
            continue
        retained = [use for use in row['consumers'] if not use.startswith('store-')]
        slot = slots.get(row['scene'])
        if slot and (row['scene'] != 'R11' or row['language'] != 'zh-Hans'):
            retained.append(f'store-{slot:02}')
        row['consumers'] = retained
    by_id = {row['id']: row for row in items}
    for group, device in LISTENING_DEVICES.items():
        for language in LANGUAGES:
            for appearance in ('light', 'dark'):
                identity = listening_id(group, language, appearance)
                row = by_id.get(identity)
                if row is None:
                    row = {'id': identity}
                    items.append(row)
                row.update(scene='R15', device=device, language=language, appearance=appearance,
                           consumers=LISTENING_CONSUMERS, origin='1.6',
                           file=raw_path(dict(scene='R15', group=group, language=language, appearance=appearance)))
    document['note'] = ('原图集按用途 ID 索引；origin 标记原图版本，1.5 / 1.6 新拍图分别位于 raw/1.5 / raw/1.6，旧图保留。'
                        '索引可包含待拍项；实际原图与捕获凭证以文件和 raw/manifest.json 为准。')
    temporary = path.with_suffix('.json.tmp')
    temporary.write_text(json.dumps(document, ensure_ascii=False, indent=2) + '\n')
    temporary.replace(path)


def option(name, default=''):
    value = os.environ.get(name, '')
    return value if value and not value.startswith('$(') else default


def csv(name, default=''):
    return option(name, default).split(',')


def validate(item, version):
    if item['scene'] not in SCENES + IPHONE_WEBSITE_SCENES + SOCIAL_SCENES + PAGES or item['language'] not in LANGUAGES:
        raise ValueError('Invalid scene/language')
    if item['scene'] in IPHONE_WEBSITE_SCENES and (item['group'] != 'iphone-medium' or item['language'] == 'zh-Hant'):
        raise ValueError('This website scene requires iPhone and a website language')
    if item['group'] not in DIMENSIONS or item['appearance'] not in ('light', 'dark') or item['systemAppearance'] not in ('light', 'dark'):
        raise ValueError('Invalid device/appearance')
    if item['orientation'] not in ('portrait', 'landscape', 'current'):
        raise ValueError('Invalid orientation')
    if not re.fullmatch(r'[A-Z]{3}', item['storefront']) or not isinstance(item['readerTextureEnabled'], bool):
        raise ValueError('Invalid storefront/texture switch')
    # The App resolves/validates these production IDs through Rust and returns a
    # receipt; exporter checks receipt before acknowledging any pixels.
    if not all(re.fullmatch(r'[a-z0-9-]+', item[k]) for k in ('appPalette', 'readerPalette')):
        raise ValueError('Invalid palette ID')
    if not re.fullmatch(r'[A-Za-z0-9-]+', item['id']):
        raise ValueError('Invalid capture ID')
    if item['scene'] == 'R15':
        if item['group'] not in LISTENING_DEVICES or item['id'] != listening_id(item['group'], item['language'], item['appearance']):
            raise ValueError('R15 requires its canonical device/language/appearance ID')
        item['rawPath'] = item.get('rawPath', raw_path(item, version))
        if version == '1.6':
            item['consumers'] = LISTENING_CONSUMERS
    if item['scene'] == 'R29':
        if item['id'] != f"R29-F-{item['language']}-{item['appearance']}" or item['orientation'] != 'portrait':
            raise ValueError('R29 requires its canonical iPhone portrait capture ID')
        item['consumers'] = ['website']
    path = raw_path(item, version)
    if item.get('rawPath', path) != path:
        raise ValueError('Capture path differs from canonical scene/device/language/appearance path')
    return item


def make_plan(root, group, version):
    matrix = option('STORE_SCREENSHOT_MATRIX')
    languages = csv('STORE_SCREENSHOT_LANGUAGES', 'zh-Hans' if option('PAGE_SHOT_SCENE') else 'zh-Hans,zh-Hant,en')
    scenes = csv('STORE_SCREENSHOT_SCENES')
    ids = csv('STORE_SCREENSHOT_IDS')
    appearances = csv('STORE_SCREENSHOT_APPEARANCES', 'light,dark' if matrix else 'light')
    if not set(languages) <= set(LANGUAGES) or not set(appearances) <= {'light', 'dark'}:
        raise ValueError('Invalid language/appearance filter')
    if matrix:
        path = Path(matrix)
        doc = json.loads((path if path.is_absolute() else root / path).read_text())
        rows = []
        for row in doc['captures']:
            d = doc['devices'][row['device']]
            if tuple(d['pixels']) != DIMENSIONS[d['group']]: raise ValueError('Matrix device dimensions differ from capture contract')
            item = dict(row, group=d['group'], orientation=d['orientation'])
            rows.append(validate(item, version))
        if len({r['id'] for r in rows}) != len(rows) or len({r['rawPath'] for r in rows}) != len(rows):
            raise ValueError('Matrix has duplicate IDs/paths')
        rows = [r for r in rows if (r['group'] == group or group == 'ipad-13' and r['group'].startswith('ipad-'))
                and r['language'] in languages and r['appearance'] in appearances
                and (scenes == [''] or r['scene'] in scenes) and (ids == [''] or r['id'] in ids)]
    else:
        page = option('PAGE_SHOT_SCENE')
        selected = [page] if page else (scenes if scenes != [''] else SCENES)
        if page: appearances = [option('PAGE_SHOT_APPEARANCE', 'light')]
        rows = []
        for language in languages:
            for appearance in appearances:
                for scene in selected:
                    app = 'apricot-' + appearance
                    reader = ('mint-' + appearance if scene == 'R12' else 'bean-light' if scene == 'R13'
                              else ('black-dark' if appearance == 'dark' else 'white-light') if scene in ('R03', 'R08', 'R09') else app)
                    orientation = option('PAGE_SHOT_ORIENTATION') if page else option('STORE_SCREENSHOT_ORIENTATION')
                    orientation = orientation or ('landscape' if group in ('duo-inner', 'ipad-landscape') or page and group == 'ipad-13' else 'current' if group.startswith('duo-') else 'portrait')
                    capture_group = group
                    if scene == 'R15' and group == 'ipad-13':
                        capture_group = 'ipad-landscape' if orientation == 'landscape' else 'ipad-portrait'
                    identity = listening_id(capture_group, language, appearance) if scene == 'R15' else (
                        f'R29-F-{language}-{appearance}' if scene == 'R29' else f'{scene}-{group}-{language}-{appearance}'
                    )
                    rows.append(validate(dict(id=identity, scene=scene, group=capture_group,
                        language=language, appearance=appearance, systemAppearance=appearance,
                        appPalette=option('STORE_SCREENSHOT_APP_PALETTE', app), readerPalette=option('STORE_SCREENSHOT_READER_PALETTE', reader),
                        readerTextureEnabled=scene in ('R01', 'R12', 'R13'), orientation=orientation,
                        storefront=option('STORE_SCREENSHOT_STOREFRONT', 'CHN' if page else 'USA')), version))
    if not rows:
        raise ValueError('No captures match the selected matrix batch')
    # A single XCTest invocation handles all selected rows. Avoid changing
    # language/posture back and forth when the matrix is ordered by scene.
    return sorted(rows, key=lambda item: (LANGUAGES.index(item['language']), item['orientation']))


def save_capture(manifest, plan_row, relative, target, config, receipt, size, desktop_language):
    values = source_library.read_json(manifest) if manifest.exists() else {}
    values[plan_row['id']] = dict(
        plan_row, rawPath=str(relative), state='captured-unreviewed', fixtureVersion=receipt['fixtureVersion'],
        applied=receipt, source_commit=config['source_commit'], source_dirty=config['source_dirty'],
        source_diff_sha256=config['source_diff_sha256'], device=config['device'], device_model=config['model'],
        runtime=config['runtime'], system_language=desktop_language, dimensions=size,
        captured_at=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), sha256=source_library.checksum(target),
        pixel_check='nonblack-native-rgb', review='pending-visual-review', libraryVersion=config['version'])
    source_library.write_json(manifest, values)


def capture(root):
    state = root / 'build/StoreScreenshots'
    config = json.loads((state / 'session.json').read_text())
    uid, seen, active = config['device'], set(), None
    desktop_language = None
    original_locale = None
    gate = None
    saved_original = False
    defaults = ('xcrun', 'simctl', 'spawn', uid, 'defaults')
    def system_languages():
        value = run(*defaults, 'read', 'NSGlobalDomain', 'AppleLanguages')
        return re.findall(r'[A-Za-z]+(?:-[A-Za-z0-9-]+)*', value)

    try:
        while not (state / 'stop').exists():
            try:
                container = Path(run('xcrun', 'simctl', 'get_app_container', uid,
                                     'dev.moonread.MoonreadUITests.xctrunner', 'data'))
            except subprocess.CalledProcessError:
                time.sleep(.5); continue  # Runner is not installed yet.
            gate = container / 'tmp/Moonread-StoreScreenshots'
            request = gate / 'request.json'
            if not request.exists():
                time.sleep(.2); continue
            request_item = json.loads(request.read_text())
            if request_item['token'] in seen:
                time.sleep(.2); continue
            kind = request_item['kind']
            if kind == 'plan':
                (gate / 'plan.json').write_text(json.dumps(config['plan']))
            elif kind == 'setup':
                item = validate(request_item['capture'], config['version'])
                if not any(all(item.get(k) == row.get(k) for k in item) for row in config['plan']):
                    raise ValueError('Request was not part of the prepared plan')
                run('xcrun', 'simctl', 'ui', uid, 'appearance', item['systemAppearance'])
                desktop_language = None
                if item['scene'] == 'R29':
                    languages = system_languages()
                    locale = run(*defaults, 'read', 'NSGlobalDomain', 'AppleLocale')
                    if original_locale is None:
                        original_locale = languages, locale
                    language = item['language']
                    target_locale = 'en_US' if language == 'en' else 'zh_CN'
                    if languages[0] != language:
                        desired = [language] + [value for value in languages if value != language]
                        run(*defaults, 'write', 'NSGlobalDomain', 'AppleLanguages', '-array', *desired)
                    if locale != target_locale:
                        run(*defaults, 'write', 'NSGlobalDomain', 'AppleLocale', target_locale)
                    desktop_language = system_languages()[0]
                    if desktop_language != language:
                        raise ValueError(f"R29 could not select simulator language {language}")
                elif item['scene'] == 'R04':
                    desktop_language = system_languages()[0]
                    if not desktop_language.startswith(item['language']):
                        raise ValueError(f"R04 needs system language {item['language']}; current {desktop_language}. Change it in simulator Settings first.")
                active = item
            elif kind == 'photo':
                item = validate(request_item['capture'], config['version'])
                if item != active: raise ValueError('Photo has no matching setup')
                app_container = Path(run('xcrun', 'simctl', 'get_app_container', uid, 'dev.moonread.Moonread', 'data'))
                receipt = json.loads((app_container / 'tmp/StoreScreenshots-fixture.json').read_text())
                for key in ('id', 'language', 'storefront', 'appPalette', 'readerPalette', 'readerTextureEnabled'):
                    if receipt[key] != item[key]: raise ValueError(f'Applied fixture differs: {key}')
                # The fixture verifies the exact book count before emitting its receipt.
                if receipt['pendingCount'] or receipt['unsupportedCount'] or receipt['libraryCount'] <= 0:
                    raise ValueError('Synthetic library is not ready')
                page, group = item['scene'] in PAGES, item['group']
                dimensions = DIMENSIONS[group]
                short, long = sorted(dimensions)
                orientation = item['orientation']
                expected = (long, short) if orientation == 'landscape' else (short, long) if orientation == 'portrait' else dimensions
                versioned = versioned_capture(item['scene'], config['version'])
                base = root / GALLERY if versioned or item['scene'] == 'R15' else root / 'build/Release' / (config['version'] + '-screenshots')
                relative = Path(raw_path(item, config['version']))
                if versioned:
                    relative = Path('raw') / config['version'] / relative.relative_to('raw')
                target = (root / 'build/PageShots' / group / (item['scene'] + '-' + ('浅' if item['appearance'] == 'light' else '深') + '.png')) if page else base / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                raw = state / 'raw.png'
                arguments = ['xcrun', 'simctl', 'io', uid, 'screenshot']
                if group.startswith('duo-'):
                    ports = run('xcrun', 'simctl', 'io', uid, 'enumerate').split('Port:')
                    matches = [p for p in ports if f'Default width: {short}' in p and f'Default height: {long}' in p]
                    if len(matches) != 1: raise ValueError('Cannot identify Duo display; select posture in DeviceHub')
                    arguments.append('--display=' + re.search(r'UUID: ([A-F0-9-]+)', matches[0]).group(1))
                run(*arguments, str(raw))
                size = struct.unpack('>II', raw.read_bytes()[16:24])
                if size != expected: raise ValueError(f'Expected {expected}, received {size}; check fullscreen/posture')
                if not opaque_pixels(raw, target, display_oriented=True): raise ValueError('Black screenshot; not acknowledged')
                raw.unlink()
                if not page:
                    manifest = (base / 'raw' / config['version'] / 'capture-manifest.json'
                                if versioned else base / 'raw/manifest.json')
                    plan_row = next(r for r in config['plan'] if r['id'] == item['id'])
                    save_capture(manifest, plan_row, relative, target, config, receipt, size, desktop_language)
                    saved_original = True
                print(f'Exported {item["id"]} {size}', flush=True)
            else: raise ValueError('Unknown exporter operation')
            seen.add(request_item['token'])
            (gate / 'ack').write_text(request_item['token'])
    except Exception as error:
        if gate is not None:
            gate.mkdir(parents=True, exist_ok=True)
            (gate / 'error.txt').write_text(str(error))
        raise
    finally:
        if original_locale is not None:
            languages, locale = original_locale
            run(*defaults, 'write', 'NSGlobalDomain', 'AppleLanguages', '-array', *languages)
            run(*defaults, 'write', 'NSGlobalDomain', 'AppleLocale', locale)
            print('Restored simulator language and locale', flush=True)
    if saved_original:
        source_library.rebuild(root)


def prepare(root, device, group, version):
    state = root / 'build/StoreScreenshots'
    state.mkdir(parents=True, exist_ok=True)
    (state / 'session.json').unlink(missing_ok=True)
    group = group or 'iphone-medium'
    if group not in DIMENSIONS:
        raise ValueError('Set STORE_SCREENSHOT_DEVICE to a documented device group')
    if not re.fullmatch(r'\d+(?:\.\d+)*', version):
        raise ValueError('Invalid MARKETING_VERSION')
    plan = make_plan(root, group, version)
    if any(item['scene'] == 'R15' for item in plan) and version != '1.6' and not versioned_capture('R15', version):
        raise ValueError('R15 output requires a registered release')
    # The selected xcodebuild destination is the only simulator we operate on.
    devices = json.loads(run('xcrun', 'simctl', 'list', 'devices', '--json'))['devices']
    runtime, selected = next((runtime, d) for runtime, ds in devices.items() for d in ds if d['udid'] == device)
    if any(d['state'] == 'Booted' and d['udid'] != device for ds in devices.values() for d in ds):
        raise ValueError('Close the other booted simulator before starting the capture batch')
    if selected['state'] != 'Booted':
        run('xcrun', 'simctl', 'boot', device)
    run('xcrun', 'simctl', 'bootstatus', device, '-b')
    state = root / 'build/StoreScreenshots'
    state.mkdir(parents=True, exist_ok=True)
    (state / 'stop').unlink(missing_ok=True)
    (state / 'session.json').write_text(json.dumps({'device': device, 'group': group, 'version': version,
        'source_commit': run('git', '-C', str(root), 'rev-parse', 'HEAD'),
        'source_dirty': bool(run('git', '-C', str(root), 'status', '--porcelain')),
        'source_diff_sha256': hashlib.sha256(run('git', '-C', str(root), 'diff', 'HEAD').encode()).hexdigest(),
        'model': selected['name'], 'runtime': runtime, 'plan': plan}))
    try:
        container = Path(run('xcrun', 'simctl', 'get_app_container', device, 'dev.moonread.MoonreadUITests.xctrunner', 'data'))
        for name in ('ack', 'request.json', 'plan.json', 'error.txt'):
            (container / 'tmp/Moonread-StoreScreenshots' / name).unlink(missing_ok=True)
    except subprocess.CalledProcessError:
        pass  # First install of the test runner.
    run('xcrun', 'simctl', 'status_bar', device, 'override', '--time', '9:41', '--dataNetwork', 'wifi',
        '--wifiMode', 'active', '--wifiBars', '3', '--cellularMode', 'active', '--cellularBars', '4',
        '--batteryState', 'charged', '--batteryLevel', '100')
    run('xcrun', 'simctl', 'ui', device, 'content_size', 'large')
    with (state / 'export.log').open('w') as log:
        subprocess.Popen([sys.executable, __file__, 'capture', '--root', str(root)],
                         stdout=log, stderr=subprocess.STDOUT, start_new_session=True)


def finish(root):
    """Stop only our export worker; preserve simulator state and widget fixtures."""
    state = root / 'build/StoreScreenshots'
    if not (state / 'session.json').exists():
        return
    (state / 'stop').touch()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['prepare', 'capture', 'finish', 'sync-sources', 'rebuild-library', 'archive-recording',
                                            'draft-delivery', 'check-delivery', 'render-card'])
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--device')
    parser.add_argument('--group')
    parser.add_argument('--version')
    parser.add_argument('--id')
    parser.add_argument('--scene')
    parser.add_argument('--label')
    parser.add_argument('--language')
    parser.add_argument('--appearance', choices=['light', 'dark'])
    parser.add_argument('--file', type=Path)
    parser.add_argument('--receipt', type=Path)
    parser.add_argument('--browser', type=Path, default=Path('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'))
    args = parser.parse_args()
    args.root = args.root.resolve()
    if args.action == 'prepare':
        prepare(args.root, args.device, args.group, args.version)
    elif args.action == 'capture':
        capture(args.root)
    elif args.action == 'sync-sources':
        sync_sources(args.root)
    elif args.action in ('draft-delivery', 'check-delivery', 'render-card'):
        import delivery
        if not args.version:
            parser.error('--version is required')
        try:
            if args.action == 'render-card':
                print(delivery.render_card(args.root, args.version, str(args.file), args.browser))
            else:
                sys.exit(1 if delivery.check(args.root, args.version, args.action == 'draft-delivery') else 0)
        except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
            parser.error(str(error))
    elif args.action == 'rebuild-library':
        source_library.rebuild(args.root)
    elif args.action == 'archive-recording':
        if not all((args.id, args.scene, args.label, args.version, args.device, args.file, args.receipt)):
            parser.error('archive-recording requires --id, --scene, --label, --version, --device, --file and --receipt')
        print(source_library.archive_recording(args.root, args))
        source_library.rebuild(args.root)
    else:
        finish(args.root)
