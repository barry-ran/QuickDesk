#!/usr/bin/env python3
"""Render the production quality overlay with Qt Quick Test and synthetic stats."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
OVERLAY = Path('QuickDesk/qml/quickdeskcomponent/VideoStatsOverlay.qml')
SOURCES = (OVERLAY, Path('QuickDesk/qml/util/QualityDiagnostics.js'),
           Path('QuickDesk/qml/component/Theme.qml'))
SCREENSHOTS = {
    f'{size}-{state}': tuple(map(int, size.split('x')))
    for size in ('320x600', '280x320') for state in ('waiting', 'measured', 'stale')
}
SCREENSHOTS['280x320-scrolled-bottom'] = (280, 320)


def source_root():
    for parent in HERE.parents:
        if (parent / OVERLAY).is_file():
            return parent
    return None


def fingerprints(root):
    return {str(path): hashlib.sha256((root / path).read_bytes()).hexdigest()
            for path in SOURCES}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root', type=Path, default=source_root(),
                        help='QuickDesk source tree; inferred from this script by default')
    parser.add_argument('--qt-root', type=Path,
                        help='Qt prefix containing bin/qmltestrunner, lib, qml and plugins')
    parser.add_argument('--qmltestrunner', default=os.environ.get('QMLTESTRUNNER'),
                        help='runner path/name; defaults to QMLTESTRUNNER, Qt prefix, then PATH')
    parser.add_argument('--output-dir', type=Path,
                        help='artifact directory; defaults to a retained OS temporary directory')
    args = parser.parse_args()
    if args.source_root is None:
        parser.error('cannot find the QuickDesk source tree; pass --source-root')
    source = args.source_root.resolve()
    for path in SOURCES:
        if not (source / path).is_file():
            parser.error(f'missing production source: {source / path}')
    qt = args.qt_root.resolve() if args.qt_root else None
    requested_runner = args.qmltestrunner or (str(qt / 'bin/qmltestrunner') if qt else 'qmltestrunner')
    located_runner = shutil.which(requested_runner)
    if not located_runner:
        parser.error('qmltestrunner is unavailable; set PATH, QMLTESTRUNNER or --qt-root')
    runner = Path(located_runner).resolve()
    output = (args.output_dir.resolve() if args.output_dir
              else Path(tempfile.mkdtemp(prefix='quickdesk-quality-diagnostics-')))
    output.mkdir(parents=True, exist_ok=True)
    for name in ('runtime', 'home', 'tmp', 'config', 'data', 'cache', 'screenshots', 'tests'):
        (output / name).mkdir(exist_ok=True, mode=0o700)
    (output / 'runtime').chmod(0o700)
    hashes = fingerprints(source)
    generated = (HERE / 'tst_diagnostics.qml.in').read_text()
    generated = generated.replace('__OVERLAY_SOURCE_URL__', json.dumps((source / OVERLAY).as_uri()))
    generated = generated.replace('__SCREENSHOT_DIRECTORY__', json.dumps(str(output / 'screenshots') + '/'))
    (output / 'tests/tst_diagnostics.qml').write_text(generated)
    for filename in SCREENSHOTS:
        (output / 'screenshots' / (filename + '.png')).unlink(missing_ok=True)
    for name in ('results.txt', 'results.xml'):
        (output / name).unlink(missing_ok=True)
    environment = os.environ.copy()
    environment.update({
        'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software',
        'QSG_RHI_BACKEND': 'software', 'QML_DISABLE_DISK_CACHE': '1',
        'HOME': str(output / 'home'), 'TMPDIR': str(output / 'tmp'),
        'XDG_RUNTIME_DIR': str(output / 'runtime'),
        'XDG_CONFIG_HOME': str(output / 'config'),
        'XDG_DATA_HOME': str(output / 'data'), 'XDG_CACHE_HOME': str(output / 'cache'),
    })
    if qt:
        environment['LD_LIBRARY_PATH'] = str(qt / 'lib') + os.pathsep + environment.get('LD_LIBRARY_PATH', '')
        environment['QT_PLUGIN_PATH'] = str(qt / 'plugins')
        environment['QML_IMPORT_PATH'] = str(qt / 'qml')
        environment['QML2_IMPORT_PATH'] = str(qt / 'qml')
    command = [str(runner), '-import', str(HERE / 'imports'), '-input', str(output / 'tests'),
               '-o', str(output / 'results.txt') + ',txt',
               '-o', str(output / 'results.xml') + ',junitxml', '-v1']
    report = {'passed': False, 'sourceUrl': (source / OVERLAY).as_uri(),
              'sourcesSha256': hashes, 'runner': str(runner), 'qtRoot': str(qt) if qt else None,
              'outputDirectory': str(output), 'platform': 'offscreen', 'scenegraph': 'software',
              'stubScope': 'QuickDesk1.0 RtcStatus enum only; clientManager is null',
              'errors': []}
    try:
        with (output / 'runner.stdout').open('w') as stdout, (output / 'runner.stderr').open('w') as stderr:
            completed = subprocess.run(command, env=environment, cwd=output,
                                       stdout=stdout, stderr=stderr, timeout=60, check=False)
        report['exitCode'] = completed.returncode
        if completed.returncode != 0:
            report['errors'].append(f'qmltestrunner exited {completed.returncode}; see results.txt')
        suite = ET.parse(output / 'results.xml').getroot()
        properties = {p.attrib['name']: p.attrib['value'] for p in suite.findall('./properties/property')}
        report['qtVersion'] = properties.get('QtVersion')
        report['qtTestVersion'] = properties.get('QTestVersion')
        report['tests'] = {key: int(suite.attrib.get(key, '0'))
                           for key in ('tests', 'failures', 'errors', 'skipped')}
        if report['tests']['tests'] != 10 or any(report['tests'][key] for key in ('failures', 'errors', 'skipped')):
            report['errors'].append('expected all ten Qt Quick checks to pass')
        log = (output / 'results.txt').read_text() + (output / 'runner.stdout').read_text()
        stderr = (output / 'runner.stderr').read_text()
        warnings = re.findall(r'^.*(?:QWARN|QFATAL|ReferenceError|TypeError|\bwarning\b).*$',
                              log + '\n' + stderr, flags=re.IGNORECASE | re.MULTILINE)
        report['warningCount'] = len(warnings)
        if warnings or stderr.strip():
            report['errors'].append('unexpected warnings/stderr; see runner logs')
        report['screenshots'] = []
        for filename, (maximum_width, maximum_height) in SCREENSHOTS.items():
            path = output / 'screenshots' / (filename + '.png')
            image = path.read_bytes()
            if image[:8] != b'\x89PNG\r\n\x1a\n':
                raise ValueError(f'invalid PNG: {path.name}')
            width, height = struct.unpack('>II', image[16:24])
            if width != maximum_width or not 0 < height <= maximum_height:
                report['errors'].append(f'unexpected screenshot bounds: {path.name} {width}x{height}')
            report['screenshots'].append({'file': str(path), 'width': width, 'height': height})
        if fingerprints(source) != hashes:
            report['errors'].append('production source changed during verification; rerun')
        report['passed'] = not report['errors']
    except (OSError, ValueError, ET.ParseError, subprocess.TimeoutExpired) as error:
        report['errors'].append(str(error))
    (output / 'result.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({key: report.get(key) for key in
                      ('passed', 'qtVersion', 'tests', 'warningCount', 'outputDirectory', 'errors')}, indent=2))
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
