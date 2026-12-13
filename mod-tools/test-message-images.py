"""Run the production PNG export UI with synthetic content on a booted test simulator."""
import json
import pathlib
import platform
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time

root = pathlib.Path(__file__).resolve().parents[1]
chat = root / 'submodules/TelegramUI/Sources/Chat'
tests = root / 'mod-tools/tests'
device, out = sys.argv[1:]
report = pathlib.Path(out).resolve()
report.mkdir(exist_ok=True, parents=True)
bundle = 'app.vasyagram.image-export-tests'


def simctl(command, *args):
    return subprocess.check_output(['xcrun', 'simctl', command, device, *args], text=True, timeout=150).strip()


def wait_for(path, seconds, recorder=None):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if recorder is None:
            if path.exists() or (path.parent / 'export-result.json').exists():
                return
        elif recorder.poll() is not None:
            raise RuntimeError(path.read_text())
        elif 'Recording started' in path.read_text():
            return
        time.sleep(0.1)
    raise TimeoutError(f'Timed out waiting for {path.name}')


with tempfile.TemporaryDirectory() as work:
    app = pathlib.Path(work) / 'MessageImages.app'
    app.mkdir()
    scene = {'UISceneConfigurationName': 'Tests', 'UISceneDelegateClassName': 'SGSimulatorTestSceneDelegate'}
    manifest = {'UIApplicationSupportsMultipleScenes': False,
                'UISceneConfigurations': {'UIWindowSceneSessionRoleApplication': [scene]}}
    (app / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=bundle, CFBundleExecutable='MessageImages', CFBundleName='MessageImages',
        CFBundlePackageType='APPL', CFBundleVersion=str(int(time.time())), CFBundleShortVersionString='1.0',
        LSRequiresIPhoneOS=True, UILaunchScreen={}, UIApplicationSceneManifest=manifest)))
    sdk = subprocess.check_output(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'], text=True).strip()
    catalog = pathlib.Path(work) / 'Buttons.xcassets'
    catalog.mkdir()
    (catalog / 'Contents.json').write_text(json.dumps({'info': {'author': 'xcode', 'version': 1}}))
    for name in ['Reply', 'Delete', 'Copy', 'Edit']:
        source = root / 'submodules/TelegramUI/Images.xcassets/Chat/Context Menu' / f'{name}.imageset'
        shutil.copytree(source, catalog / source.name)
    subprocess.run(['xcrun', 'actool', catalog, '--platform', 'iphonesimulator', '--minimum-deployment-target',
                    '15.0', '--target-device', 'iphone', '--compile', app], check=True)
    subprocess.run(['xcrun', '--sdk', 'iphonesimulator', 'swiftc', '-sdk', sdk,
                    '-target', f'{platform.machine()}-apple-ios15.0-simulator',
                    chat / 'SGMessageImageExport.swift', chat / 'SGMessageImagePreview.swift', chat / 'SGMessageMenuBar.swift',
                    chat / 'SGMessageGeneration.swift', chat / 'SGMessageGenerationController.swift',
                    tests / 'SimulatorTestSceneDelegate.swift', tests / 'MessageImageExportTests.swift',
                    '-o', app / 'MessageImages'], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', app], check=True)
    simctl('install', app)
    documents = pathlib.Path(simctl('get_app_container', bundle, 'data')) / 'Documents'
    artifacts = ['export-result.json', 'export-light.png', 'export-dark.png']
    for name in [*artifacts, 'export-start', 'export-ready']:
        (documents / name).unlink(missing_ok=True)
    try:
        simctl('launch', bundle)
        wait_for(documents / 'export-ready', 90)
        log = report / 'export-video.log'
        with log.open('w') as output:
            recorder = subprocess.Popen(['xcrun', 'simctl', 'io', device, 'recordVideo', '--codec=h264', '--force',
                                         report / 'export-preview.mp4'], stdout=output, stderr=subprocess.STDOUT)
            try:
                wait_for(log, 30, recorder)
                (documents / 'export-start').touch()
                wait_for(documents / 'export-result.json', 45)
            finally:
                recorder.send_signal(signal.SIGINT)
                recorder.wait(timeout=30)
        if not (report / 'export-preview.mp4').stat().st_size:
            raise RuntimeError('Empty preview recording')
        result = json.loads((documents / 'export-result.json').read_bytes())
        print(json.dumps(result, indent=2))
        sys.exit(0 if result['passed'] else 1)
    finally:
        for name in artifacts:
            if (documents / name).is_file():
                shutil.copyfile(documents / name, report / name)
        simctl('terminate', bundle)
