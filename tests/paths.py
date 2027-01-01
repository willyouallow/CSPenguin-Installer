"""Check generated paths with fake Wine; never start Wine or a user service."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

try:
    import gi
    gi.require_version('Gio', '2.0')
    from gi.repository import Gio, GLib
    try:
        gi.require_version('GioUnix', '2.0')
        from gi.repository import GioUnix
        DesktopAppInfo = GioUnix.DesktopAppInfo
    except (ImportError, ValueError):
        DesktopAppInfo = Gio.DesktopAppInfo
except ImportError:
    DesktopAppInfo = None


SOURCE = (Path(__file__).resolve().parents[1] / 'install.sh').read_text()


def function(name):
    body = SOURCE.split(name + '() {\n', 1)[1].split('\n}\n', 1)[0]
    return name + '() {\n' + body + '\n}\n'


class Paths(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix='csp-paths.')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def generate(self, name):
        home = self.root / name
        launcher = home / '.local/share/cspenguin'
        runtime = launcher / 'wine-11.4'
        prefix = home / 'prefix $HOME $(printf prefix)'
        session = self.root / 'runtime'
        session.mkdir(mode=0o700, exist_ok=True)
        paint = prefix / 'drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO PAINT/CLIPStudioPaint.exe'
        studio = paint.parent.parent / 'CLIP STUDIO/CLIPStudio.exe'
        env = dict(HOME=str(home), PATH='/usr/bin:/bin', DISPLAY='', XDG_RUNTIME_DIR=str(session),
                   XDG_CONFIG_HOME=str(home / '.config'), XDG_DATA_HOME=str(home / '.local/share'),
                   XDG_CACHE_HOME=str(home / '.cache'),
                   CSP_WINDOW_FIXES='0', DBUS_SESSION_BUS_ADDRESS='unix:path=' + str(self.root / 'no-bus'),
                   LAUNCHER_DIR=str(launcher), WINE_DIR=str(runtime), WINE_BIN=str(runtime / 'bin/wine'),
                   WINESERVER_BIN=str(runtime / 'bin/wineserver'), WINEPREFIX=str(prefix),
                   FREETYPE_DIR=str(runtime / 'lib/freetype2-2.13.2'), CSP_INSTALL_PATH=str(paint),
                   STUDIO_EXE=str(studio), LAUNCH_SCRIPT=str(launcher / 'csp-launch.sh'),
                   LAUNCHER_STUDIO=str(launcher / 'clipstudio-launch.sh'),
                   CSP_TEST_RECORD=str(self.root / 'record.json'))
        for key in ('LANG', 'LC_ALL', 'TMPDIR'):
            if key in os.environ:
                env[key] = os.environ[key]
        (runtime / 'bin').mkdir(parents=True)
        fake = runtime / 'bin/wine'
        fake.write_text('''#!/usr/bin/python3 -I
import json, os, sys
from pathlib import Path
keys = ['WINEPREFIX', 'WINESERVER', 'LD_LIBRARY_PATH', 'WINEDLLPATH', 'DXVK_CONFIG_FILE',
        'DXVK_STATE_CACHE_PATH', '__GL_SHADER_DISK_CACHE_PATH', 'PATH']
Path(os.environ['CSP_TEST_RECORD']).write_text(json.dumps(dict(args=sys.argv[1:], env={k: os.environ[k] for k in keys}, priority=os.getpriority(os.PRIO_PROCESS, 0))))
sys.exit(19)
''')
        fake.chmod(0o755)
        shutil.copyfile(fake, runtime / 'bin/wineserver')
        (runtime / 'bin/wineserver').chmod(0o755)
        # Exercise the templates in isolation, without the installer's main flow.
        script = 'set -euo pipefail\n_save_launcher() { cat > "$1"; chmod 755 "$1"; }\n'
        script += '_save_text() { cat > "$1"; }\n'
        for name in ('_systemd_quote', '_desktop_string', '_desktop_exec', '_write_thumbnailer_entry'):
            script += function(name)
        for name in ('_write_dialog_helper', '_virtual_desktop_launch', '_write_launchers', '_write_prewarm_service'):
            script += function(name)
        script += '_write_launchers\n_write_prewarm_service\n'
        env['DESKTOP_FILE'] = str(home / '.local/share/applications/clipstudiopaint.desktop')
        env['DESKTOP_STUDIO'] = str(home / '.local/share/applications/clipstudio.desktop')
        env['ICON_PAINT'] = str(home / 'icons/paint.png')
        env['ICON_STUDIO'] = str(home / 'icons/studio.png')
        Path(env['DESKTOP_FILE']).parent.mkdir(parents=True)
        entry = '_save_text "$DESKTOP_FILE" 755 << EOF\n'
        script += entry + SOURCE.split(entry, 1)[1].split('ok "desktop entries"', 1)[0]
        env['THUMBNAILER_BIN'] = str(home / '.local/bin/clip-thumbnailer')
        env['THUMBNAILER_ENTRY'] = str(home / '.local/share/thumbnailers/clip.thumbnailer')
        thumbnailer = Path(env['THUMBNAILER_BIN'])
        thumbnailer.parent.mkdir(parents=True)
        thumbnailer.write_text('''#!/usr/bin/python3 -I
import json, os, sys
from pathlib import Path
Path(os.environ['CSP_TEST_RECORD']).write_text(json.dumps(dict(args=sys.argv[1:], priority=os.getpriority(os.PRIO_PROCESS, 0))))
sys.exit(19)
''')
        thumbnailer.chmod(0o755)
        Path(env['THUMBNAILER_ENTRY']).parent.mkdir(parents=True)
        script += '_write_thumbnailer_entry "$THUMBNAILER_ENTRY"\n'
        subprocess.run(['bash'], input=script, text=True, env=env, check=True, capture_output=True)
        return env

    def test_shell_paths_are_literal(self):
        for name in ('plain', 'space and Кириллица', 'dollar $HOME $(printf home)',
                     'quote " and apostrophe \'', 'backtick `printf home`', r'back\slash %Q',
                     'newline\n', 'tab\tand carriage\rreturn'):
            with self.subTest(name=name):
                env = self.generate(name)
                for script, exe in [('LAUNCH_SCRIPT', 'CSP_INSTALL_PATH'), ('LAUNCHER_STUDIO', 'STUDIO_EXE')]:
                    result = subprocess.run([env[script]], env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 19, result.stderr)
                    record = json.loads(Path(env['CSP_TEST_RECORD']).read_text())
                    self.assertEqual(record['args'], [env[exe]])
                    self.assertEqual(record['env']['WINEPREFIX'], env['WINEPREFIX'])
                    self.assertEqual(record['env']['WINESERVER'], env['WINESERVER_BIN'])
                    for key in ('DXVK_STATE_CACHE_PATH', '__GL_SHADER_DISK_CACHE_PATH'):
                        self.assertEqual(record['env'][key], env['WINEPREFIX'])
                    self.assertEqual(record['env']['DXVK_CONFIG_FILE'], env['WINEPREFIX'] + '/dxvk.conf')
                    self.assertEqual(record['env']['PATH'], env['WINE_DIR'] + '/bin:/usr/bin:/bin')
                    self.assertEqual(record['env']['LD_LIBRARY_PATH'], env['FREETYPE_DIR'] + '/lib64:' + env['FREETYPE_DIR'] + '/lib32')
                    self.assertEqual(record['env']['WINEDLLPATH'], env['LAUNCHER_DIR'])

    def test_runtime_suffixes_stay_literal(self):
        env = self.generate('runtime suffixes')
        env['LD_LIBRARY_PATH'] = '/missing/$HOME/$(printf expanded)/`printf expanded`'
        env['WINEDLLPATH'] = '/missing/"quoted"/back\\slash'
        for key in ('LAUNCH_SCRIPT', 'LAUNCHER_STUDIO'):
            result = subprocess.run([env[key]], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 19, result.stderr)
            record = json.loads(Path(env['CSP_TEST_RECORD']).read_text())['env']
            self.assertEqual(record['LD_LIBRARY_PATH'], env['FREETYPE_DIR'] + '/lib64:' + env['FREETYPE_DIR'] + '/lib32:' + env['LD_LIBRARY_PATH'])
            self.assertEqual(record['WINEDLLPATH'], env['LAUNCHER_DIR'] + ':' + env['WINEDLLPATH'])

    def launch(self, app, env):
        context = Gio.AppLaunchContext()
        for key in os.environ:
            context.unsetenv(key)
        for key, value in env.items():
            context.setenv(key, value)
        pids = []
        # Older GioUnix typelibs expose this as a static alias of Gio's method.
        # An explicit instance works with that alias and with newer bound methods.
        DesktopAppInfo.launch_uris_as_manager(app, [], context, GLib.SpawnFlags.DO_NOT_REAP_CHILD, None, None,
                                             lambda app, pid, data: pids.append(pid), None)
        self.assertEqual(len(pids), 1)
        _, status = os.waitpid(pids[0], 0)
        self.assertEqual(os.waitstatus_to_exitcode(status), 19)
        record = json.loads(Path(env['CSP_TEST_RECORD']).read_text())
        self.assertEqual(record['priority'], os.getpriority(os.PRIO_PROCESS, 0))
        return record['args']

    @unittest.skipUnless(DesktopAppInfo, 'Python GObject/Gio unavailable')
    def test_desktop_exec_and_icon_paths(self):
        for name in ('simple', 'desktop "quote" \\ $HOME `backtick`',
                     'desktop "quote" \\ $HOME `backtick` %Q=literal', 'desktop\n\t\r'):
            env = self.generate(name)
            for key, exe in [('DESKTOP_FILE', 'CSP_INSTALL_PATH'), ('DESKTOP_STUDIO', 'STUDIO_EXE')]:
                with self.subTest(name=name, key=key):
                    app = DesktopAppInfo.new_from_filename(env[key])
                    self.assertIsNotNone(app)
                    self.assertEqual(app.get_icon().get_file().get_path(), env['ICON_PAINT' if key == 'DESKTOP_FILE' else 'ICON_STUDIO'])
                    self.assertEqual(self.launch(app, env), [env[exe]])
            # Use Gio's actual command parser for both desktop action commands.
            entry = GLib.KeyFile()
            entry.load_from_file(env['DESKTOP_FILE'], 0)
            for action, args in [('WineD3D', [env['CSP_INSTALL_PATH']]), ('WineConfig', ['winecfg.exe'])]:
                with self.subTest(name=name, action=action):
                    entry.set_string('Desktop Entry', 'Exec', entry.get_string('Desktop Action ' + action, 'Exec'))
                    self.assertEqual(self.launch(DesktopAppInfo.new_from_keyfile(entry), env), args)

    def test_thumbnailer_legacy_repair_and_custom_entry(self):
        env = self.generate('thumbnail "quote" \\ $HOME `backtick` %Q')
        path = Path(env['THUMBNAILER_ENTRY'])
        expected = path.read_text()
        legacy = '[Thumbnailer Entry]\nTryExec={0}\nExec="{0}" %i %o\nMimeType=application/x-clip;\n'.format(env['THUMBNAILER_BIN'])
        script = 'set -euo pipefail\n_save_text() { cat > "$1"; }\n'
        for name in ('_desktop_string', '_desktop_exec', '_write_thumbnailer_entry'):
            script += function(name)
        script += '_write_thumbnailer_entry "$THUMBNAILER_ENTRY"\n'
        for contents in (legacy, '# custom thumbnailer\n'):
            path.write_text(contents)
            subprocess.run(['bash'], input=script, text=True, env=env, check=True, capture_output=True)
            self.assertEqual(path.read_text(), expected if contents == legacy else contents)

    @unittest.skipUnless(DesktopAppInfo, 'Python GObject/Gio unavailable')
    def test_thumbnailer_entry(self):
        env = self.generate('thumbnail "quote" \\ $HOME `backtick` %Q=literal')
        entry = GLib.KeyFile()
        entry.load_from_file(env['THUMBNAILER_ENTRY'], 0)
        self.assertEqual(entry.get_string('Thumbnailer Entry', 'TryExec'), env['THUMBNAILER_BIN'])
        # Feed the command through Gio after substituting the thumbnailer fields.
        command = entry.get_string('Thumbnailer Entry', 'Exec')
        self.assertTrue(command.endswith(' %i %o'))
        desktop = GLib.KeyFile()
        for key, value in [('Type', 'Application'), ('Name', 'Thumbnail test'),
                           ('Exec', command[:-6] + ' "input image.clip" "output image.png"')]:
            desktop.set_string('Desktop Entry', key, value)
        self.assertEqual(self.launch(DesktopAppInfo.new_from_keyfile(desktop), env), ['input image.clip', 'output image.png'])

    def test_relative_path_from_newline_cwd(self):
        env = self.generate('relative')
        drives = Path(env['WINEPREFIX']) / 'dosdevices'
        drives.mkdir(parents=True)
        (drives.parent / 'drive_c').mkdir()
        (drives / 'c:').symlink_to('../drive_c')
        (drives / 'z:').symlink_to('/')
        converter = Path(env['WINE_DIR']) / 'bin/winepath'
        converter.write_text('#!/bin/sh\nprintf "converted\\0"\n')
        converter.chmod(0o755)
        physical = self.root / 'drawings\n'
        physical.mkdir()
        alias = self.root / 'alias'
        alias.symlink_to(physical)
        env['PWD'] = str(alias)
        result = subprocess.run([env['LAUNCH_SCRIPT'], 'image.clip'], cwd=alias, env=env, capture_output=True)
        self.assertEqual(result.returncode, 19, result.stderr)
        self.assertEqual(json.loads(Path(env['CSP_TEST_RECORD']).read_text())['args'], [env['CSP_INSTALL_PATH'], 'converted'])

    @unittest.skipUnless(shutil.which('systemd-analyze'), 'systemd-analyze unavailable')
    def test_systemd_paths_parse_without_warnings(self):
        env = self.generate('service "quote" \\ $HOME ${HOME} $$ `backtick` path %Q\n\t\r')
        unit = Path(env['HOME']) / '.config/systemd/user/csp-wineserver.service'
        # verify checks syntax, not runtime environment-variable expansion.
        start = next(line for line in unit.read_text().splitlines() if line.startswith('ExecStart='))
        self.assertIn('$$HOME $${HOME} $$$$', start)
        self.assertIn('%%Q', start)
        env['SYSTEMD_UNIT_PATH'] = str(unit.parent) + ':/usr/lib/systemd/user'
        result = subprocess.run(['systemd-analyze', '--user', '--man=no', 'verify', str(unit)],
                                env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, '')

    @unittest.skipUnless(shutil.which('desktop-file-validate'), 'desktop-file-validate unavailable')
    def test_desktop_files_validate(self):
        env = self.generate('validate "quote" \\ $HOME `backtick` %Q\n\t\r')
        for key in ('DESKTOP_FILE', 'DESKTOP_STUDIO'):
            result = subprocess.run(['desktop-file-validate', env[key]], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main()
