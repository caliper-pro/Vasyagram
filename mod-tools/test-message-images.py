"""Exercise message actions and validate exported files with synthetic content in a simulator."""
import json
from contextlib import contextmanager
import pathlib
import platform
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import zipfile

root = pathlib.Path(__file__).resolve().parents[1]
chat = root / 'submodules/TelegramUI/Sources/Chat'
tests = root / 'mod-tools/tests'
simulator_udid, out = sys.argv[1:]
report = pathlib.Path(out).resolve()
report.mkdir(exist_ok=True, parents=True)
bundle = 'app.vasyagram.image-export-tests'


def simctl(command, *args):
    return subprocess.check_output(['xcrun', 'simctl', command, simulator_udid, *args], text=True, timeout=150).strip()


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


@contextmanager
def record_preview():
    video = report / 'export-preview.mp4'
    for attempt in range(2):
        log = report / ('export-video.log' if attempt == 0 else 'export-video-retry.log')
        with log.open('w') as output:
            recorder = subprocess.Popen(['xcrun', 'simctl', 'io', simulator_udid, 'recordVideo', '--codec=h264',
                                         '--force', video], stdout=output, stderr=subprocess.STDOUT)
            try:
                try:
                    wait_for(log, 30, recorder)
                except TimeoutError:
                    if attempt:
                        raise
                    print('Recorder startup timed out. Retrying before starting the preview.', flush=True)
                    continue
                yield
                return
            finally:
                recorder.send_signal(signal.SIGINT)
                try:
                    recorder.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    recorder.kill()
                    recorder.wait()
                    raise


with tempfile.TemporaryDirectory() as work:
    app = pathlib.Path(work) / 'MessageImages.app'
    app.mkdir()
    shutil.copyfile(root / 'submodules/MediaPlayer/Tests/Fixtures/fragment720.mp4', app / 'fragment720.mp4')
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
    swiftc = ['xcrun', '--sdk', 'iphonesimulator', 'swiftc', '-sdk', sdk,
              '-target', f'{platform.machine()}-apple-ios15.0-simulator']
    objects = []
    for module, sources in [
        ('Camera', [root / 'submodules/Camera/Sources/RoundVideoControls.swift']),
        ('SGSimpleSettings', [root / 'Swiftgram/SGSimpleSettings/Sources/SGSpeechSettings.swift',
                              root / 'Swiftgram/SGSimpleSettings/Sources/SGLocalFeedSettings.swift']),
        ('SwiftSignalKit', sorted((root / 'submodules/SSignalKit/SwiftSignalKit/Source').rglob('*.swift')) +
                           sorted((root / 'Swiftgram/SGSwiftSignalKit/Sources').rglob('*.swift'))),
        ('LocalAudioTranscription', sorted((root / 'submodules/Media/LocalAudioTranscription/Sources').glob('*.swift'))),
    ]:
        obj = pathlib.Path(work) / f'{module}.o'
        subprocess.run([*swiftc, '-I', work, '-module-name', module, '-parse-as-library', '-whole-module-optimization',
                        '-enable-testing', '-emit-object', '-emit-module', '-emit-module-path',
                        pathlib.Path(work) / f'{module}.swiftmodule', *sources, '-o', obj], check=True)
        objects.append(obj)
    # Compile the drawer factory without pulling the full TelegramUI dependency graph into the simulator host.
    controller = (chat.parent / 'TelegramRootController.swift').read_text()
    start = controller.index('    private static func menuButton(', controller.index('class RootTabDrawer:'))
    end = controller.index('\n    }', start) + len('\n    }')
    factory = pathlib.Path(work) / 'DrawerFactory.swift'
    factory.write_text('import UIKit\n@MainActor enum DrawerFactory {\n' +
                       controller[start:end].replace('private static func', 'static func', 1) + '\n}\n')
    subprocess.run([*swiftc, '-I', work, *objects, factory,
                    root / 'submodules/Media/ConvertOpusToAAC/Sources/AACWriter.swift',
                    root / 'Swiftgram/SGSettingsUI/Sources/SGSpeechLanguageController.swift',
                    root / 'Swiftgram/SGSettingsUI/Sources/SGExteraAttributionCell.swift',
                    root / 'submodules/TelegramUI/Components/News/NewsScreen/Sources/NewsLocalChannelsController.swift',
                    root / 'submodules/TelegramUI/Components/VideoMessageCameraScreen/Sources/RoundVideoControlsView.swift',
                    chat / 'SGMessageImageExport.swift', chat / 'SGMessageImagePreview.swift', chat / 'SGMessageMenuBar.swift',
                    chat / 'SGMessageGeneration.swift', chat / 'SGMessageGenerationController.swift',
                    root / 'Swiftgram/SGSimpleSettings/Sources/SGHistoryExportOptions.swift',
                    chat / 'SGHistoryExport.swift', chat / 'SGHistoryExportController.swift',
                    tests / 'SimulatorTestSceneDelegate.swift', tests / 'MessageImageExportTests.swift',
                    '-o', app / 'MessageImages'], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', app], check=True)
    simctl('install', app)
    documents = pathlib.Path(simctl('get_app_container', bundle, 'data')) / 'Documents'
    artifacts = ['export-result.json', 'export-light.png', 'export-dark.png', 'history.zip', 'migrated-history.zip',
                 'account.zip', 'account-media.zip', 'account-music.zip', 'account-details.zip', 'account-other.zip']
    for name in [*artifacts, 'export-start', 'export-ready']:
        (documents / name).unlink(missing_ok=True)
    try:
        simctl('launch', bundle)
        wait_for(documents / 'export-ready', 90)
        if not (documents / 'export-ready').exists():
            raise RuntimeError((documents / 'export-result.json').read_text())
        with record_preview():
            (documents / 'export-start').touch()
            wait_for(documents / 'export-result.json', 120)
        if not (report / 'export-preview.mp4').stat().st_size:
            raise RuntimeError('Empty preview recording')
        result = json.loads((documents / 'export-result.json').read_bytes())
        print(json.dumps(result, indent=2))
        if not result['passed']:
            sys.exit(1)
        with zipfile.ZipFile(documents / 'history.zip') as archive:
            assert archive.testzip() is None
            folder, = [path.removesuffix('result.json') for path in archive.namelist() if path.endswith('result.json')]
            history = json.loads(archive.read(folder + 'result.json'))
            assert history['name'] == 'Friends <&>'
            messages = history['messages']
            assert [m['id'] for m in messages] == [1, 2, 4, 5, 6]
            assert messages[0]['text'] == '<script>hello</script>\n👋' and messages[0]['from'] == '<Alice>'
            assert [m.get('file') for m in messages] == [None, 'media/2.jpg', None, None, None]
            html = archive.read(folder + 'messages.html').decode()
            assert '<script>' not in html and '<Alice>' not in html and '&lt;script&gt;hello&lt;/script&gt;' in html
            assert 'Friends &lt;&amp;&gt;' in html and 'src="media/2.jpg"' in html
            assert html.index('id="m1"') < html.index('id="m2"') < html.index('id="m6"')
            assert archive.read(folder + 'media/2.jpg').startswith(b'\xff\xd8')
            assert not any('page-' in path for path in archive.namelist())
        print('History ZIP verified: ordering, escaping, attachment limits and relative paths')
        with zipfile.ZipFile(documents / 'migrated-history.zip') as archive:
            assert archive.testzip() is None
            folder, = [path.removesuffix('result.json') for path in archive.namelist() if path.endswith('result.json')]
            messages = json.loads(archive.read(folder + 'result.json'))['messages']
            assert [m['text'] for m in messages[:2]] == ['Oldest', 'Old photo']
            assert messages[1]['date'] == messages[2]['date']
            ids = [m['id'] for m in messages]
            assert ids[0] < ids[1] < 0 and ids[2:] == [1, 2, 4, 5, 6]
            files = [m['file'] for m in messages if 'file' in m]
            assert files == [f'media/{ids[1]}.jpg', 'media/2.jpg']
            html = archive.read(folder + 'messages.html').decode()
            positions = [html.index(f'id="m{identifier}"') for identifier in ids]
            assert positions == sorted(positions)
            for name in files:
                assert f'src="{name}"' in html and archive.read(folder + name).startswith(b'\xff\xd8')
        print('Migrated group ZIP verified: chronological order and distinct IDs, anchors and attachments')
        with zipfile.ZipFile(documents / 'account.zip') as archive:
            assert archive.testzip() is None
            folder, = [path.removesuffix('index.html') for path in archive.namelist() if path.endswith('index.html')]
            result = json.loads(archive.read(folder + 'result.json'))
            html = archive.read(folder + 'index.html').decode()
            assert result['personal_information']['id'] == 123 and result['contacts'] == [{'id': 456, 'first_name': '<Friend>'}]
            assert '<script>' not in html and '&lt;script&gt;profile&lt;/script&gt;' in html
            assert '&lt;Friend&gt;' in html and 'Alice &lt;&amp;&gt;' in html
            assert [c['name'] for c in result['chats']] == ['Alice <&>', '../Group']
            assert [c['category'] for c in result['chats']] == [0x20, 0x80]
            assert [c['only_my_messages'] for c in result['chats']] == [False, True]
            for number, chat_info in enumerate(result['chats'], start=1):
                path = chat_info['folder'] + '/'
                assert path == f'chats/chat_{number}/' and f'href="{path}messages.html"' in html
                messages = json.loads(archive.read(folder + path + 'result.json'))['messages']
                assert len(messages) == chat_info['messages'] == 2
                assert [m['id'] for m in messages] == ([1, 2] if number == 1 else [-2147483646, 2])
                page = archive.read(folder + path + 'messages.html').decode()
                assert ('Incoming' in page) == (number == 1)
                for message in messages:
                    assert archive.read(folder + path + message['file']).startswith(b'\xff\xd8')
            assert len([name for name in archive.namelist() if name.endswith('.jpg')]) == 4
            assert not any('..' in name or 'page-' in name or 'chat_3' in name for name in archive.namelist())
        print('Account ZIP verified: selected data, separate chats, own author and migrated attachments')
        with zipfile.ZipFile(documents / 'account-media.zip') as archive:
            assert archive.testzip() is None
            folder, = [path.removesuffix('index.html') for path in archive.namelist() if path.endswith('index.html')]
            result = json.loads(archive.read(folder + 'result.json'))
            html = archive.read(folder + 'index.html').decode()
            assert set(result) == {'profile_pictures', 'stories', 'profile_music'}
            pictures, stories, music = result['profile_pictures'], result['stories'], result['profile_music']
            assert [p['id'] for p in pictures] == [5, 9] and pictures[1]['skip_reason'] == 'unavailable'
            assert [s['id'] for s in stories] == [8, 5] and stories[0]['skip_reason'] == 'size_limit'
            assert stories[1]['pinned'] and stories[1]['expires'] == '1970-01-01T00:01:00Z'
            assert len(music) == 1 and music[0]['skip_reason'] == 'not_selected'
            assert all('file' not in item for item in [pictures[1], stories[0], music[0]])
            assert '<script>' not in html and '&lt;script&gt;story&lt;/script&gt;' in html and 'A &amp; B — ../song' in html
            paths = [pictures[0]['file'], stories[1]['file']]
            assert paths == ['profile_pictures/5.jpg', 'stories/5.jpg']
            for path in paths:
                assert f'href="{path}"' in html and archive.read(folder + path).startswith(b'\xff\xd8')
            assert {p for p in archive.namelist() if not p.endswith('/')} == {folder + p for p in [*paths, 'index.html', 'result.json']}
        with zipfile.ZipFile(documents / 'account-music.zip') as archive:
            assert archive.testzip() is None
            folder, = [path.removesuffix('index.html') for path in archive.namelist() if path.endswith('index.html')]
            result = json.loads(archive.read(folder + 'result.json'))
            assert set(result) == {'profile_music'}
            track, = result['profile_music']
            assert track['text'] == 'A & B — ../song' and track['file'] == 'profile_music/5.wav' and 'skip_reason' not in track
            assert f'href="{track["file"]}"' in archive.read(folder + 'index.html').decode()
            assert archive.read(folder + track['file']).startswith(b'RIFF\x28\x00\x00\x00WAVE')
            assert not any('..' in name for name in archive.namelist())
        print('Account media ZIPs verified: story expiry, size limits, track list, downloads and links')
        with zipfile.ZipFile(documents / 'account-details.zip') as archive:
            assert archive.testzip() is None
            folder, = [path.removesuffix('index.html') for path in archive.namelist() if path.endswith('index.html')]
            html = archive.read(folder + 'index.html').decode()
            result = json.loads(archive.read(folder + 'result.json'))
            assert set(result) == {'sessions', 'web_sessions', 'other_data'}
            device, = result['sessions']
            website, = result['web_sessions']
            dates = {'created': '1970-01-01T00:00:01Z', 'last_active': '1970-01-01T00:00:02Z'}
            assert device == dict(dates, last_ip='192.0.2.1', last_region='North', last_country='Test', platform='iOS',
                                  system_version='26', application_name='A & B', application_version='2', device_model='<Phone>')
            assert website == dict(dates, last_ip='2001:db8::1', last_region='East', platform='Web', domain_name='example.org',
                                   bot_username='demo_bot', browser='<script>browser</script>')
            assert '<script>' not in html and '&lt;Phone&gt;' in html and 'A &amp; B' in html and '@demo_bot' in html
            assert '&lt;script&gt;browser&lt;/script&gt;' in html and 'href="lists/other_data.json"' in html
            assert result['other_data'] == {'CaseSensitive': [3, True, '<script>other</script>', 'Привет']}
            assert json.loads(archive.read(folder + 'lists/other_data.json')) == result['other_data']
            assert {p for p in archive.namelist() if not p.endswith('/')} == {folder + p for p in ['index.html', 'result.json', 'lists/other_data.json']}
        with zipfile.ZipFile(documents / 'account-other.zip') as archive:
            assert archive.testzip() is None
            index, = [p for p in archive.namelist() if not p.endswith('/')]
            assert index.endswith('result.json') and json.loads(archive.read(index)) == {'other_data': [1, 2]}
        print('Account details validated with separate website and device fields and an intact Takeout document')
    finally:
        for name in artifacts:
            if (documents / name).is_file():
                shutil.copyfile(documents / name, report / name)
        # A crash during startup already terminated the app. Preserve the original error.
        try:
            simctl('terminate', bundle)
        except subprocess.SubprocessError as error:
            print(f'Simulator cleanup: {error}', file=sys.stderr)
