import json
import math
import plistlib
import struct
import sys
from pathlib import Path

directory = Path(sys.argv[1])
manifest = json.loads((directory / 'scene.json').read_text())
assert manifest['bundleID'] == 'com.chiimagnus.RoamerTestApp'
assert manifest['pid'] > 0 and manifest['debuggerDetached']
assert manifest['source'].startswith('Apple libViewDebuggerSupport')
assert not manifest['capturesAreAtomic']
oracle = json.loads(Path(sys.argv[2]).read_text())
assert oracle['open'] and oracle['session'], 'fixture space must be open'
assert oracle['units'] == 'meters' and oracle['matrixLayout'] == 'column-major'
assert len(oracle['entities']) == 5, 'fixture must contain exactly five entities'
assert {entity['name'] for entity in oracle['entities']} == {
    'RoamerSceneOrigin', 'RotatedParent', 'DraggableCube', 'OccludingCube', 'ReferencePlane'
}, 'incomplete fixture oracle'
expected = {entity['id']: entity for entity in oracle['entities']}
assert len(expected) == 5, 'duplicate fixture entity IDs'
matched = set()
fixture_root_id = next(entity['id'] for entity in oracle['entities']
                       if entity['name'] == oracle['referenceSpace'])
identity = [[float(column==row) for row in range(4)] for column in range(4)]


def compose(parent, local):
    return [[sum(parent[inner][row]*local[column][inner] for inner in range(4))
             for row in range(4)] for column in range(4)]

def matrix(properties):
    values = {prop['name']: prop['value']['associatedValue'] for prop in properties['elements']}
    rotation = values['rotation']
    rotation_x, rotation_y, rotation_z, rotation_w = rotation
    scale = values['scale']
    translation = values['translation']
    return [
        [(1-2*(rotation_y**2+rotation_z**2))*scale[0], 2*(rotation_x*rotation_y+rotation_z*rotation_w)*scale[0], 2*(rotation_x*rotation_z-rotation_y*rotation_w)*scale[0], 0],
        [2*(rotation_x*rotation_y-rotation_z*rotation_w)*scale[1], (1-2*(rotation_x**2+rotation_z**2))*scale[1], 2*(rotation_y*rotation_z+rotation_x*rotation_w)*scale[1], 0],
        [2*(rotation_x*rotation_z+rotation_y*rotation_w)*scale[2], 2*(rotation_y*rotation_z-rotation_x*rotation_w)*scale[2], (1-2*(rotation_x**2+rotation_y**2))*scale[2], 0],
        translation + [1],
    ]

def compare(actual, wanted):
    assert len(actual) == len(wanted)
    for left, right in zip(actual, wanted):
        if isinstance(left, list):compare(left, right)
        else:assert math.isclose(left, right, abs_tol=1e-5), (left, right)

def visit(entity, parent_matrix, fixture_parent, published, native_ids):
    components = {component['name']: component for component in entity['components']['elements']}
    local = matrix(components['Transform']['properties'])
    reference = compose(parent_matrix, local)
    entity_id = str(entity['id']['id'])
    assert entity_id not in native_ids, entity_id
    native_ids.add(entity_id)
    actual = published[entity_id]
    assert actual['name'] == entity['name']
    parent_id = entity.get('parentID')
    assert actual.get('parentID') == (str(parent_id['id']) if parent_id else None)
    compare(actual['localTransformColumns'], local)
    compare(actual['referenceTransformColumns'], reference)
    # The native capture includes platform-created ancestors outside the
    # Fixture's RealityView content root. Its reference space is not the
    # app oracle's world space. Check both absolute native composition and
    # root-relative app geometry rather than assuming identical origins.
    relative = identity if entity_id == fixture_root_id else (
        compose(fixture_parent, local) if fixture_parent is not None else None)
    if entity_id in expected:
        wanted = expected[entity_id]
        matched.add(entity_id)
        assert entity['name'] == wanted['name']
        compare(local, wanted['localTransformColumns'])
        assert relative is not None, 'Fixture entity is outside its declared root'
        compare(relative, wanted['sceneTransformColumns'])
        if 'ModelComponent' in components:
            properties = components['ModelComponent']['properties']['elements']
            mesh = next(prop['value']['associatedValue'] for prop in properties if prop['name']=='mesh')
            bounds = next(prop['value']['associatedValue'] for prop in mesh['value']['elements'] if prop['name']=='bounds')
            points = {prop['name']:prop['value']['associatedValue'] for prop in bounds['value']['elements']}
            compare(points['min'],wanted['localBounds']['min'])
            compare(points['max'],wanted['localBounds']['max'])
        print(entity['name'], 'native transform/bounds match root-relative oracle', relative[3][:3])
    for child in entity.get('children',{}).get('elements',[]):
        visit(child, reference, relative, published, native_ids)

for capture in manifest['scenes']:
    assert capture['units'] == 'meters' and capture['sourceVersion'] == '2.0'
    native = plistlib.loads((directory / capture['nativeCapturePath']).read_bytes())
    configuration = plistlib.loads(native['internals']['sceneConfiguration'])
    assert configuration['bundleID'] == manifest['bundleID']
    scene = plistlib.loads(native['internals']['sceneDebugRepresentation'])
    published = {entity['id']: entity for entity in capture['entities']}
    assert len(published) == len(capture['entities'])
    native_ids = set()
    for entity in scene['entities']['elements']:
        visit(entity, identity, None, published, native_ids)
    assert native_ids == set(published)
    for entity in capture['entities']:
        wanted = expected.get(entity['id'])
        if wanted is None:
            continue
        assert entity['name'] == wanted['name']
        compare(entity['localTransformColumns'], wanted['localTransformColumns'])
        if wanted['parent'] is not None:
            assert entity['parentID'] == wanted['parent']
        if 'localBounds' in wanted:
            compare(entity['localModelBounds']['min'], wanted['localBounds']['min'])
            compare(entity['localModelBounds']['max'], wanted['localBounds']['max'])
        else:
            assert entity.get('localModelBounds') is None
assert matched == set(expected), (matched,set(expected))
published = {entity['id'] for capture in manifest['scenes'] for entity in capture['entities']}
assert set(expected) <= published
assert len(manifest['layouts']) == len(manifest['scenes'])
scenes_by_index = {scene['index']: scene for scene in manifest['scenes']}
for layout in manifest['layouts']:
    scene = scenes_by_index[layout['sceneIndex']]
    models = [entity for entity in scene['entities'] if entity.get('localModelBounds') is not None]
    assert layout['modelCount'] == len(models)
    index_path = directory / layout['indexPath']
    assert index_path.is_file(), f'missing scene index: {layout["indexPath"]}'
    index_text = index_path.read_text()
    sections = index_text.strip().split('\n\n')
    entries = sections[1:] if models else []
    assert len(entries) == len(models), (layout['indexPath'], len(entries), len(models))
    for number, (entry, entity) in enumerate(zip(entries, models), 1):
        lines = entry.splitlines()
        expected_name = entity['name'] or '(unnamed)'
        assert lines[0] == f'[{number}] {expected_name}', (number, lines[0])
        assert lines[1] == f'ID {entity["id"]}', (number, lines[1])
        assert lines[2].startswith('origin (') and lines[2].endswith(') m'), (number, lines[2])
        indexed_origin = [float(value.strip()) for value in lines[2][8:-3].split(',')]
        origin = entity['referenceTransformColumns'][3][:3]
        compare(indexed_origin, origin)
    if not models:
        assert 'NO OWN-MODEL GEOMETRY' in index_text
    assert len(layout['views']) == 4
    assert {view['projection'] for view in layout['views']} == {'overview', 'top', 'front', 'side'}
    assert len({view['pixelsPerMeter'] for view in layout['views'] if view['projection'] != 'overview'}) == 1
    assert layout['axisLengthMeters'] == 0.12
    for view in layout['views']:
        assert (view['width'], view['height']) == (1600, 1080)
        image = (directory / view['path']).read_bytes()
        assert image[:8] == b'\x89PNG\r\n\x1a\n'
        assert struct.unpack('>II', image[16:24]) == (1600, 1080)
assert (directory / manifest['screenshot']['path']).is_file()
print('Native raw/published geometry, complete scene index and four layout PNGs PASS; 5 independent oracle entities matched')
