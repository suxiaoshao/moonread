"""Match the local layout plan, original captures and rendered channel files."""
from collections import defaultdict
import html
import json
import os
from pathlib import Path
import re
import struct
import subprocess
from tempfile import TemporaryDirectory
from urllib.parse import quote

from source_library import DEVICES, LANGUAGES, catalogue, checksum, read_json, within, write_json, write_text

GROUPS = {'iphone': {'F': 'iPhone'}, 'ipad': {'P': 'iPad 竖屏', 'L': 'iPad 横屏'},
          'duo': {'O': 'Duo 外屏', 'I': 'Duo 内屏'}}
CHANNELS = {'screenshots': 'slots', 'post': 'items', 'creative': 'items'}


def layouts(template):
    """Read the JSON array used by art.html without executing the local JavaScript."""
    script = (template / 'layouts.js').read_text(encoding='utf-8')
    start = re.search(r'^const\s+layouts\s*=\s*', script, re.MULTILINE)
    if not start:
        raise ValueError('Missing template layouts')
    rows, _ = json.JSONDecoder().raw_decode(script, start.end())
    files = set()
    for row in rows:
        name = row['file']
        path = Path(name)
        if (not re.fullmatch(r'[a-zA-Z0-9/-]+\.png', name) or path.as_posix() != name
                or path.is_absolute() or path.parts[0] not in CHANNELS or name in files):
            raise ValueError(f'Invalid or duplicate layout path: {name}')
        if row['lang'] not in LANGUAGES or not row['ids'] or len(row['dims']) != 2:
            raise ValueError(f'Invalid layout: {name}')
        if path.parts[0] == 'screenshots':
            if (len(path.parts) != 4 or path.parts[1] != row['lang'] or path.parts[2] not in GROUPS
                    or path.stem != f"{row['n']:02d}"):
                raise ValueError(f'Expected screenshots/<locale>/<iphone|ipad|duo>/NN.png: {name}')
        files.add(name)
    return rows


def dimensions(path):
    with path.open('rb') as stream:
        header = stream.read(24)
    if header[:16] != b'\x89PNG\r\n\x1a\n\0\0\0\rIHDR' or len(header) != 24:
        raise ValueError('无效 PNG')
    return list(struct.unpack('>II', header[16:24]))


def originals(root):
    """Do not trust device labels in the final manifest. Use the matched capture receipt."""
    captures = {}
    for asset in catalogue(root)['assets']:
        if asset['kind'] != 'screenshot':
            continue
        for use in asset['uses']:
            if use.get('receipt'):
                captures[use['id'], asset['path']] = (use, asset['sha256'])
    return captures


def card(root, base, plan, sources, captures, rendered=None):
    path = Path(plan['file'])
    image = rendered or within(base / path, base / path.parts[0])
    if not rendered and image != base / path:
        raise ValueError('请提供实际渠道文件')
    if not image.is_file():
        raise ValueError('缺少成品文件')
    size = dimensions(image)
    if size != plan['dims']:
        raise ValueError(f"成图尺寸 {size} 与计划 {plan['dims']} 不符")
    store = path.parts[0] == 'screenshots'
    locale = plan['lang']
    row = dict(file=str(image.relative_to(root)), locale=locale, id=path.stem,
               dimensions=size, bytes=image.stat().st_size, outputSHA256=checksum(image),
               rawIds=plan['ids'], rawFiles=[], rawSHA256=[])
    if store:
        row.update(device=path.parts[2], slot=path.stem)
    poses = set()
    for key in plan['ids']:
        source = sources[key]
        raw = source['rawFile']
        if (key, raw) not in captures:
            raise ValueError(f'{key} 未找到匹配 ID、原图和摘要的拍摄回执')
        use, digest = captures[key, raw]
        if digest != source['sha256'] or (use.get('capturedLanguage') or use['language']) != locale:
            raise ValueError(f'{key} 原图摘要或语言不符')
        if not re.fullmatch(r'[a-zA-Z0-9-]+', key):
            raise ValueError('Invalid capture ID')
        asset = base / 'template/assets' / (key + '.png')
        if checksum(asset) != source['assetSHA256']:
            raise ValueError(f'{key} 排版素材摘要不符')
        if store:
            group = use.get('capturedGroup') or use['device']
            device = DEVICES.get(group, group)
            if device not in GROUPS[row['device']]:
                raise ValueError(f"{key} 设备组与原图 {group} 不符")
            poses.add(device)
        row['rawFiles'].append(raw)
        row['rawSHA256'].append(digest)
    return row, poses


def locations(root, version):
    if not re.fullmatch(r'\d+(?:\.\d+)*', version):
        raise ValueError('Invalid version')
    base = root / 'build/Release' / (version + '-submission')
    output = root / 'build/Work' / ('release-' + version) / 'delivery'
    return base, output


def render_card(root, version, name, browser):
    """Render one planned local card in a temporary browser profile, never into the submission."""
    root = root.resolve()
    base, output = locations(root, version)
    template = base / 'template'
    plan = next((item for item in layouts(template) if item['file'] == name), None)
    if not plan:
        raise ValueError('Specify the exact --file from layouts.js')
    width, height = plan['dims']
    page = template / 'art.html'
    if not page.is_file():
        raise ValueError('Missing local template/art.html')
    target = output / 'rendered' / name
    target.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=target.parent) as work:
        image = Path(work) / 'card.png'
        subprocess.run([browser, '--headless', '--no-first-run', '--disable-background-networking',
                        '--host-resolver-rules=MAP * ~NOTFOUND', '--user-data-dir=' + work,
                        '--hide-scrollbars', '--force-device-scale-factor=1', '--virtual-time-budget=5000',
                        f'--window-size={width},{height}', f'--screenshot={image}',
                        page.as_uri() + '?card=' + quote(name)], check=True, timeout=90)
        card(root, base, plan, read_json(template / 'sources.json'), originals(root), image)
        image.replace(target)
    return target


def check(root, version, draft=False):
    """Draft manifests go to Work only. A check never promotes drafts or changes a release."""
    root = root.resolve()
    base, output = locations(root, version)
    plan = layouts(base / 'template')
    sources = read_json(base / 'template/sources.json')
    captures = originals(root)
    expected = defaultdict(list)
    for item in plan:
        expected[item['file'].split('/')[0]].append(item)
    issues, cards = [], []
    covered = defaultdict(set)
    scenes = defaultdict(list)
    for channel, field in CHANNELS.items():
        manifest = base / channel / 'manifest.json'
        actual = {}
        if not draft and manifest.is_file():
            doc = read_json(manifest)
            if doc['version'] != version:
                issues.append(f'{channel} 清单版本不符')
            rows = doc[field]
            actual = {row['file']: row for row in rows}
            if len(rows) != len(actual):
                issues.append(f'{channel} 清单路径重复')
            if channel == 'screenshots':
                order = defaultdict(list)
                for row in rows:
                    order[row['locale'], row['device']].append(row['slot'])
                for group, slots in order.items():
                    if slots != sorted(slots):
                        issues.append(f'{group} 商店顺序与编号不符')
        generated = []
        if channel == 'screenshots':
            numbers = defaultdict(list)
            for item in expected[channel]:
                numbers[Path(item['file']).parent].append(item['n'])
            for group, slots in numbers.items():
                if slots != list(range(1, len(slots) + 1)):
                    issues.append(f'{group} 排版顺序不连续')
        for item in expected[channel]:
            name = item['file']
            label = name + ' · ' + ', '.join(item['ids'])
            if channel == 'screenshots':
                scenes[item['lang']].extend(key.split('-')[0] for key in item['ids'])
            saved = actual.pop(str(base.relative_to(root) / name), None)
            try:
                row, poses = card(root, base, item, sources, captures)
                if not draft:
                    if saved is None:
                        raise ValueError('缺交付记录')
                    changed = [k for k, v in row.items() if saved.get(k) != v]
                    if changed:
                        raise ValueError('清单与文件或计划不符 ' + ', '.join(changed))
                if channel == 'screenshots':
                    covered[row['locale'], row['device']].update(poses)
                generated.append(row)
                cards.append((row['file'], label))
            except (ValueError, KeyError, OSError) as error:
                issues.append(f'{label} · {error}')
        for name in actual:
            issues.append(f'清单存在计划外成品 {name}')
        if draft and expected[channel]:
            write_json(output / channel / 'manifest.json', {'version': version, field: generated})

    for lang in LANGUAGES:
        for group, devices in GROUPS.items():
            seen = covered[lang, group]
            missing = set(devices) - seen if group == 'duo' else set()
            if not seen or missing:
                names = '、'.join(label for key, label in devices.items() if key in missing) or group
                reference = '、'.join(dict.fromkeys(scenes[lang]))
                suffix = f'（本语言排版场景供对照 {reference}）' if reference else ''
                issues.append(f'{lang} 缺少 {names} 商店成品{suffix}')
    render_review(output / 'index.html', root, base, cards, issues, version, draft)
    print(f"{len(cards)}/{len(plan)} 张通过，{len(issues)} 项待处理")
    for issue in issues:
        print(issue)
    return issues


def render_review(page, root, base, cards, issues, version, draft):
    title = f"月读 {version} · " + ('待核对草稿' if draft else '成品与来源核对')
    lines = ['<!doctype html><html lang="zh-CN"><meta charset="utf-8">',
             '<meta name="viewport" content="width=device-width,initial-scale=1">',
             f'<title>{title}</title><style>',
             'body{font:16px/1.6 system-ui;max-width:1200px;margin:auto;padding:24px;color-scheme:light dark;background:Canvas;color:CanvasText}',
             'section{display:grid;grid-template-columns:repeat(auto-fill,minmax(220px,1fr));gap:20px}',
             'img{display:block;width:100%;margin-bottom:8px}a{overflow-wrap:anywhere;color:inherit}li{color:light-dark(#9b3515,#ffa780)}',
             f'</style><h1>{title}</h1><p>{len(cards)} 张已核对，{len(issues)} 项待处理</p><ul>']
    lines.extend(f'<li>{html.escape(issue)}</li>' for issue in issues)
    lines.append('</ul>')
    groups = defaultdict(list)
    for filename, label in cards:
        groups[str((root / filename).parent.relative_to(base))].append((filename, label))
    for group, entries in groups.items():
        lines.append(f'<h2>{html.escape(group)}</h2><section>')
        for filename, label in sorted(entries):
            url = quote(os.path.relpath(root / filename, page.parent))
            lines.append(f'<a href="{url}"><img loading="lazy" src="{url}" alt="">{html.escape(label)}</a>')
        lines.append('</section>')
    write_text(page, '\n'.join(lines) + '\n</html>\n')
