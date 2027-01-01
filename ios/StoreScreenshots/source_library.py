"""Rebuild the local originals catalogue from uses and capture receipts."""
from collections import defaultdict
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
from tempfile import NamedTemporaryFile, TemporaryDirectory
from urllib.parse import quote

GALLERY = Path('build/Release/1.4-screenshots')
LANGUAGES = ['zh-Hans', 'zh-Hant', 'en']
DEVICES = {'iphone-medium': 'F', 'ipad-portrait': 'P', 'ipad-landscape': 'L',
           'duo-outer': 'O', 'duo-inner': 'I'}
SCENES = {
    '书架管理': {'R29': 'TXT 导入', 'R05': '文件夹书架', 'R16': '首页与继续阅读',
             'R17': '筛选与虚拟书架', 'R20': '首页布局', 'R22': '作者作品', 'B01': '简介与标签'},
    '阅读': {'R01': '纸色正文', 'R02': '排版设置', 'R12': '薄荷配色', 'R13': '竹绿配色',
           'R14': '配色展示（用途变体）', 'R09': '书内搜索', 'book-search': '书内搜索与返回', 'jump-history': '跳转历史', 'curl': '仿真翻页'},
    '听书': {'R15': '播放条', 'listening-selection': '听书选区'},
    '标注与批注': {'R06': '记录列表', 'R08': '批注详情'},
    '同步与系统入口': {'R03': '跨设备续读提示', 'R04': '继续阅读小组件'},
    '阅读统计': {'R07': '阅读时段'},
    '数据管理': {'R10': '数据管理总览', 'R19': '备份恢复预览', 'R21': '存储空间',
             'M01': '小说资料导出', 'M02': '小说资料分享与存储'},
    'AI': {'R11': '阅读回顾'},
}


def checksum(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def write_text(path, content):
    if path.exists() and path.read_text(encoding='utf-8') == content:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, mode='w', encoding='utf-8', delete=False) as stream:
        temporary = Path(stream.name)
        try:
            stream.write(content)
            stream.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def write_json(path, document):
    write_text(path, json.dumps(document, ensure_ascii=False, indent=2) + '\n')


def read_json(path):
    return json.loads(path.read_text(encoding='utf-8'))


def within(path, directory):
    resolved = path.resolve()
    if not resolved.is_relative_to(directory.resolve()):
        raise ValueError(f'Path outside {directory}: {path}')
    return resolved


def receipt_image(base, raw_path):
    path = within(base / raw_path, base / 'raw')
    if path.suffix.lower() != '.png':
        raise ValueError(f'Expected a native PNG: {raw_path}')
    return path


def screenshot_receipts(root):
    """Index the active receipt sets. Old replaced/diagnostic sets remain in place."""
    result = defaultdict(list)
    release = root / 'build/Release'
    for base in sorted(release.glob('*-screenshots')):
        for manifest in [base / 'raw/manifest.json', *sorted((base / 'raw').glob('*/capture-manifest.json'))]:
            if not manifest.is_file():
                continue
            for key, row in read_json(manifest).items():
                if not row.get('rawPath') or not row.get('sha256'):
                    continue
                result[key].append((manifest, receipt_image(base, row['rawPath']), row))
    return result


def archive_recording(root, args):
    """Copy an explicitly selected native recording with its originating log."""
    for value in (args.id, args.scene):
        if not re.fullmatch(r'[A-Za-z0-9-]+', value):
            raise ValueError('Invalid recording ID or scene')
    if not re.fullmatch(r'\d+(?:\.\d+)*', args.version):
        raise ValueError('Invalid recording version')
    original = within(root / args.file, root / 'build')
    receipt = within(root / args.receipt, root / 'build')
    if original.suffix.lower() not in ('.mp4', '.mov') or not original.is_file() or not receipt.is_file():
        raise ValueError('Expected a recording and its native recording log')
    log = receipt.read_text(encoding='utf-8')
    outputs = re.findall(r'^Wrote video to: (.+)$', log, flags=re.MULTILINE)
    if ('Recording completed.' not in log or len(outputs) != 1
            or (root / outputs[0]).resolve() != original):
        raise ValueError('Native recording log does not confirm this original')
    with original.open('rb') as stream:
        if stream.read(8)[4:] != b'ftyp':
            raise ValueError('Expected a native MP4 or MOV')

    version = within(root / GALLERY / 'recordings' / args.version, root / 'build/Release')
    destination = version / args.id
    video = 'original' + original.suffix.lower()
    metadata = dict(id=args.id, scene=args.scene, label=args.label, origin=args.version,
                    device=args.device, language=args.language, appearance=args.appearance,
                    consumers=['acceptance'], original=str(original.relative_to(root)),
                    originalReceipt=str(receipt.relative_to(root)), file=video, sha256=checksum(original),
                    receipt='record.log', receiptSHA256=checksum(receipt))
    if destination.exists():
        if (read_json(destination / 'capture.json') != metadata
                or checksum(destination / video) != metadata['sha256']
                or checksum(destination / 'record.log') != metadata['receiptSHA256']):
            raise ValueError(f'Archive ID already holds a different original or receipt: {args.id}')
        return destination

    version.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix='.recording-', dir=version) as stage:
        stage = Path(stage)
        shutil.copyfile(original, stage / video)
        shutil.copyfile(receipt, stage / 'record.log')
        if (checksum(stage / video) != metadata['sha256']
                or checksum(stage / 'record.log') != metadata['receiptSHA256']):
            raise ValueError('Recording or receipt changed during archival')
        write_json(stage / 'capture.json', metadata)
        stage.rename(destination)
    return destination


def capture_group(row):
    group = row.get('group')
    if group == 'ipad-13':
        return 'ipad-landscape' if row.get('orientation') == 'landscape' else 'ipad-portrait'
    return group


def catalogue(root):
    base = root / GALLERY
    sources = base / 'sources.json'
    indexed = read_json(sources)['items'] if sources.is_file() else []
    legacy = {row['id']: receipt_image(base, row['file']) for row in indexed}
    if len(legacy) != len(indexed):
        raise ValueError('sources.json has duplicate IDs')
    selections_path = base / 'library-selections.json'
    selections = read_json(selections_path) if selections_path.is_file() else {}
    selected = {(item['id'], root / item['receipt']) for item in selections.get('screenshots', [])}
    receipts = screenshot_receipts(root)
    total = base / 'raw/manifest.json'
    assets, new_receipts, seen_selections = {}, defaultdict(list), set()
    audit = {'missingReceipts': [], 'totalDifferences': [], 'unreferenced': [], 'pendingRecordings': []}

    def relative(path):
        return path.relative_to(root).as_posix()

    def add(kind, path, use, digest=None):
        if path not in assets:
            if digest is None and path.is_file():
                digest = checksum(path)
            assets[path] = dict(kind=kind, path=relative(path), sha256=digest, uses=[])
        assets[path]['uses'].append(use)
        return assets[path]['sha256']

    for row in indexed:
        key = row['id']
        path = legacy[key]
        use = {name: row[name] for name in ('id', 'scene', 'origin', 'device', 'language', 'appearance', 'consumers')}
        digest = add('screenshot', path, use)
        # A manifest key can be a use alias. Only accept an embedded capture ID
        # that names that same physical file in the legacy uses index.
        candidates = [entry for entry in receipts[key] if base in entry[0].parents]
        candidates.sort(key=lambda entry: entry[0] != total)
        for manifest, captured_path, receipt in candidates:
            supplied_id = receipt.get('id', key)
            if (captured_path == path and receipt['sha256'] == digest
                    and (supplied_id == key or legacy.get(supplied_id) == path)):
                use.update(receipt=relative(manifest), captureID=supplied_id, review=receipt.get('review'),
                           capturedGroup=capture_group(receipt), capturedLanguage=receipt.get('language'))
                break
        if 'receipt' not in use:
            audit['missingReceipts'].append(dict(id=key, path=relative(path), missingFile=digest is None))
        if use.get('receipt') != relative(total):
            audit['totalDifferences'].append(dict(id=key, path=relative(path), receipt=use.get('receipt')))

    for key, entries in sorted(receipts.items()):
        for manifest, path, row in entries:
            selection = (key, manifest)
            if selection in selected:
                seen_selections.add(selection)
            origin = row.get('libraryVersion')
            if origin is None and selection not in selected:
                continue
            if key in legacy and legacy[key] == path:
                continue  # The consumer index owns these uses.
            if origin is None:
                origin = (manifest.parent.name if manifest.name == 'capture-manifest.json'
                          else manifest.parents[1].name.removesuffix('-screenshots'))
            new_receipts[key, origin, path].append((manifest, row))

    for (key, origin, path), candidates in sorted(new_receipts.items()):
        manifest, row = candidates[0]
        use = dict(id=key, scene=row['scene'], origin=origin, device=capture_group(row),
                   language=row['language'], appearance=row['appearance'], consumers=row.get('consumers', []))
        digest = add('screenshot', path, use)
        for manifest, row in candidates:
            if row.get('id', key) == key and row['sha256'] == digest:
                use.update(scene=row['scene'], device=capture_group(row), language=row['language'],
                           appearance=row['appearance'], consumers=row.get('consumers', []),
                           receipt=relative(manifest), captureID=key, review=row.get('review'))
                break
        else:
            audit['missingReceipts'].append(dict(id=key, path=relative(path), missingFile=digest is None))

    if selected - seen_selections:
        raise ValueError(f'Selections missing from capture manifests: {sorted(selected - seen_selections)}')

    # An old snapshot identifies historical originals, never proof of a current delivery.
    history = {}
    for snapshot in sorted((root / 'build/Release/media-library').glob('history-*.json')):
        for entry in read_json(snapshot)['assets']:
            history[entry['path'], entry['sha256']] = entry
    for path in sorted((base / 'raw').rglob('*.png')):
        if path.resolve() in assets:
            continue
        historical = history.get((relative(path), checksum(path))) if history else None
        if historical:
            for use in historical['uses']:
                add('historical', path, dict(use, receipt=None), historical['sha256'])
        else:
            audit['unreferenced'].append(dict(path=relative(path)))

    for record in sorted((base / 'recordings').glob('*/*/capture.json')):
        row = read_json(record)
        path = within(record.parent / row['file'], record.parent)
        receipt = within(record.parent / row['receipt'], record.parent)
        use = {key: row[key] for key in ('id', 'scene', 'label', 'origin', 'device', 'language', 'appearance', 'consumers')}
        use.update(receipt=relative(receipt), registration=relative(record), review='acceptance')
        if (not path.is_file() or not receipt.is_file() or checksum(path) != row['sha256']
                or checksum(receipt) != row['receiptSHA256']):
            audit['pendingRecordings'].append(dict(id=row['id'], path=relative(path), reason='归档摘要或回执待核对'))
            continue
        add('recording', path, use, digest=row['sha256'])

    for path in selections.get('pendingRecordings', []):
        audit['pendingRecordings'].append(dict(path=relative(within(root / path, root / 'build'))))
    by_digest = defaultdict(list)
    for asset in assets.values():
        if asset['sha256']:
            by_digest[asset['sha256']].append(asset['path'])
    shared = {digest: sorted(paths) for digest, paths in by_digest.items() if len(paths) > 1}
    return dict(assets=sorted(assets.values(), key=lambda asset: asset['path']), shared=shared, audit=audit)


def render(root, location, data):
    template = Path(__file__).with_name('source_library.html').read_text(encoding='utf-8')

    def url(path):
        target = root / path
        return quote(os.path.relpath(target, location.parent))

    view = dict(groups=SCENES, assets=[], audit={})
    for asset in data['assets']:
        item = dict(asset, href=url(asset['path']) if asset['sha256'] else None, uses=[],
                    copies=data['shared'].get(asset['sha256'], []))
        for use in asset['uses']:
            item['uses'].append(dict(use, receiptHref=url(use['receipt']) if use.get('receipt') else None))
        view['assets'].append(item)
    for key, values in data['audit'].items():
        view['audit'][key] = [
            dict(row, href=url(row['path']) if (root / row['path']).is_file() else None,
                 receiptHref=url(row['receipt']) if row.get('receipt') else None)
            for row in values
        ]
    blob = json.dumps(view, ensure_ascii=False, separators=(',', ':')).replace('<', '\\u003c')
    write_text(location, template.replace('__DATA__', blob))


def rebuild(root, output=None):
    root = root.resolve()
    data = catalogue(root)
    output = output or root / GALLERY
    write_json(output / 'library.json', data)
    render(root, output / 'index.html', data)
    for kind in ('screenshot', 'recording', 'historical'):
        found = [row for row in data['assets'] if row['kind'] == kind and row['sha256']]
        print(f"{kind}: {len(found)} originals, {sum(len(row['uses']) for row in found)} uses")
    print(', '.join(f'{key}: {len(rows)}' for key, rows in data['audit'].items()))
    return data
