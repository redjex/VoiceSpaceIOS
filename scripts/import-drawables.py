#!/usr/bin/env python3
"""Copies the Android drawables into the asset catalog: vectors -> template SVG, Figma PNG bitmaps as is."""
import os, sys, glob, json, shutil
import xml.etree.ElementTree as ET
A = '{http://schemas.android.com/apk/res/android}'
android = sys.argv[1]
res = os.path.join(android, 'app/src/main/res')
catalog = os.path.join(os.path.dirname(__file__), '../VoiceSpace/Resources/Assets.xcassets')

def color(value):
    if not value or value.startswith('@android:color/transparent'): return 'none', 1.0
    value = value.lstrip('#')
    alpha = 1.0
    if len(value) == 8: alpha = int(value[:2], 16) / 255; value = value[2:]
    return '#' + value, alpha

def imageset(name, filename, data, template, vector):
    folder = os.path.join(catalog, name + '.imageset'); os.makedirs(folder, exist_ok=True)
    open(os.path.join(folder, filename), 'wb').write(data)
    props = {}
    if vector: props['preserves-vector-representation'] = True
    if template: props['template-rendering-intent'] = 'template'
    json.dump({'images': [{'filename': filename, 'idiom': 'universal'}], 'info': {'author': 'xcode', 'version': 1},
               **({'properties': props} if props else {})}, open(os.path.join(folder, 'Contents.json'), 'w'))

for path in sorted(glob.glob(os.path.join(res, 'drawable/*.xml'))):
    root = ET.parse(path).getroot()
    if root.tag != 'vector' or 'voice_mark' in path: continue
    name = os.path.basename(path)[:-4]
    w = root.get(A + 'width').replace('dp', ''); h = root.get(A + 'height').replace('dp', '')
    vw = root.get(A + 'viewportWidth'); vh = root.get(A + 'viewportHeight')
    def paths(node):
        out = []
        for child in node:
            if child.tag == 'group':
                tx = child.get(A + 'translateX', '0'); ty = child.get(A + 'translateY', '0')
                out.append(f'<g transform="translate({tx} {ty})">' + ''.join(paths(child)) + '</g>')
            elif child.tag == 'path':
                fill, fa = color(child.get(A + 'fillColor'))
                stroke, sa = color(child.get(A + 'strokeColor'))
                sa *= float(child.get(A + 'strokeAlpha', '1'))
                attrs = [f'd="{child.get(A + "pathData")}"', f'fill="{"#FFFFFF" if fill != "none" else "none"}"']
                if fill != 'none' and fa < 1: attrs.append(f'fill-opacity="{fa:.3f}"')
                if stroke != 'none':
                    attrs += ['stroke="#FFFFFF"', f'stroke-width="{child.get(A + "strokeWidth", "1")}"',
                              f'stroke-linecap="{child.get(A + "strokeLineCap", "butt")}"',
                              f'stroke-linejoin="{child.get(A + "strokeLineJoin", "miter")}"']
                    if sa < 1: attrs.append(f'stroke-opacity="{sa:.3f}"')
                out.append('<path ' + ' '.join(attrs) + '/>')
        return out
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {vw} {vh}">' + ''.join(paths(root)) + '</svg>'
    imageset(name, name + '.svg', svg.encode(), True, True)

for path in sorted(glob.glob(os.path.join(res, 'drawable-nodpi/*'))):
    name, ext = os.path.splitext(os.path.basename(path))
    if not name.startswith('figma_') and name not in ('live_chat_artwork',): continue
    imageset(name, os.path.basename(path), open(path, 'rb').read(), False, False)
print('ok')
