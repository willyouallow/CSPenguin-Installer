"""Exercise the generated dialog helper on a private Weston/Xwayland display."""

import fcntl
import mmap
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time


def probe():
    print('Weston ready', flush=True)
    try:
        from Xlib import X, Xatom, display
    except ImportError:
        return print('skip: python-xlib unavailable')

    # Rootful Xwayland needs no window manager. Only this sandbox can connect.
    server = subprocess.Popen(['Xwayland', '-shm', '-extension', 'GLX', '-ac',
                               '-nolisten', 'tcp', '-displayfd', '1'], stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL)
    number = server.stdout.readline().strip()
    if not number:
        return print('skip: Xwayland failed to start')
    os.environ['DISPLAY'] = f':{int(number)}'
    d = display.Display()
    root = d.screen().root
    mask = X.FocusChangeMask | X.ButtonPressMask | X.ButtonReleaseMask
    root.change_attributes(event_mask=mask)
    desktop = root.create_window(0, 0, 640, 480, 0, X.CopyFromParent, event_mask=mask)
    desktop.set_wm_class('desktop', 'explorer.exe')
    desktop.map()

    def window(kind='DIALOG', owner=None, pid=os.getpid(), studio=False):
        w = desktop.create_window(0, 0, 320, 240, 0, X.CopyFromParent, event_mask=mask)
        w.set_wm_class('studio' if studio else 'paint', 'CLIPStudio.exe' if studio else 'CLIPStudioPaint.exe')
        if studio:
            w.set_wm_name('CLIP STUDIO')  # Both the main window and its dialogs.
        elif kind == 'NORMAL':
            w.set_wm_name('CLIP STUDIO PAINT')
        w.change_property(d.intern_atom('_NET_WM_PID'), Xatom.CARDINAL, 32, [pid])
        w.change_property(d.intern_atom('_NET_WM_WINDOW_TYPE'), Xatom.ATOM, 32,
                          [d.intern_atom('_NET_WM_WINDOW_TYPE_' + kind)])
        if owner:
            w.set_wm_transient_for(owner)
            w.change_property(d.intern_atom('_NET_WM_STATE'), Xatom.ATOM, 32,
                              [d.intern_atom('_NET_WM_STATE_MODAL')])
        w.map()
        return w

    main = window('NORMAL')
    modal = window(owner=main)
    tool = window('UTILITY', main)
    orphan = window()
    main.configure(stack_mode=X.Above)
    # The first window in the top-down scan claims Xwayland's PID, which lacks the exe mapping.
    foreign = window(owner=main, pid=server.pid)
    desktop.set_input_focus(X.RevertToParent, X.CurrentTime)
    main.warp_pointer(50, 50)
    d.sync()
    while d.pending_events():
        d.next_event()

    source = Path('/install.sh').read_text().split("<<'PYEOF'\n", 1)[1].split('\nPYEOF\n', 1)[0]
    Path('csp-dialogs.py').write_text(source)
    exe = Path('CLIP STUDIO PAINT/CLIPStudioPaint.exe')
    exe.parent.mkdir()
    exe.write_bytes(b'MZ')

    def expect_stack(expected, watcher=None):
        watcher = watcher or helper
        deadline = time.monotonic() + 3
        while (stack := desktop.query_tree().children) != expected:
            assert watcher.poll() is None, 'helper exited early'
            assert time.monotonic() < deadline, (stack, expected)
            time.sleep(0.01)
        assert d.get_input_focus().focus == desktop, 'helper stole focus'
        assert watcher.poll() is None, 'helper exited before main window destruction'

    with exe.open('rb') as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ):
        helper = subprocess.Popen([sys.executable, '-I', 'csp-dialogs.py', exe])
        expect_stack([tool, orphan, main, modal, foreign])
        # A forwarded launch may finish before the original, or outlive it.
        # In the latter case its helper must take over the same desktop.
        with open('csp-dialogs.py', 'rb') as guard:
            try:
                fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                raise AssertionError('helper did not take the installation lock')
        previous = helper
        helper = subprocess.Popen(previous.args)
        previous.terminate()
        previous.wait(timeout=3)
        main.configure(stack_mode=X.Above)
        expect_stack([tool, orphan, foreign, main, modal])
        nested = window(owner=modal)
        main.configure(stack_mode=X.Above)
        expect_stack([tool, orphan, foreign, main, modal, nested])
        # Only the nested dialog slipped behind Paint. Raising it just above
        # Paint would leave it covered by its own parent.
        nested.configure(sibling=main, stack_mode=X.Below)
        expect_stack([tool, orphan, foreign, main, modal, nested])
        # Both descendants are above Paint but below modal. Keep the
        # independent dialog on top and the grandchild above its parent.
        d.grab_server()
        other = window(owner=main)
        leaf = window(owner=nested)
        nested.configure(sibling=modal, stack_mode=X.Below)
        leaf.configure(sibling=modal, stack_mode=X.Below)
        d.ungrab_server()
        expect_stack([tool, orphan, foreign, main, modal, nested, leaf, other])
        # Update a mapped dialog without a ConfigureNotify or a second map.
        leaf.set_wm_transient_for(other)
        expect_stack([tool, orphan, foreign, main, modal, nested, other, leaf])
        leaf.set_wm_transient_for(nested)
        leaf.configure(sibling=main, stack_mode=X.Below)
        expect_stack([tool, orphan, foreign, main, modal, nested, leaf, other])
        leaf.destroy()
        other.destroy()
        # Cyclic owner hints must neither reorder the pair nor stall repairs.
        d.grab_server()
        first = window(owner=main)
        second = window(owner=first)
        first.set_wm_transient_for(second)
        modal.configure(stack_mode=X.Above)
        d.ungrab_server()
        expect_stack([tool, orphan, foreign, main, first, second, modal, nested])
        first.destroy()
        second.destroy()
        # A restack can follow a sequence of position-only changes.
        for x in range(8):
            main.configure(x=x)
            d.sync()
        main.configure(stack_mode=X.Above)
        expect_stack([tool, orphan, foreign, main, modal, nested])
        # Queue a drag followed by a restack in one server grab. Windows can
        # disappear or be remapped before the observer reads their properties.
        d.grab_server()
        for x in range(250):
            nested.configure(x=x)
        transient = window(owner=main)
        transient.destroy()
        nested.unmap()
        nested.map()
        main.configure(stack_mode=X.Above)
        d.ungrab_server()
        d.sync()
        expect_stack([tool, orphan, foreign, main, modal, nested])
        nested.unmap()
        main.configure(stack_mode=X.Above)
        expect_stack([tool, orphan, foreign, nested, main, modal])
        for child in (tool, orphan, foreign, nested):
            child.destroy()
        studio = Path('CLIP STUDIO/CLIPStudio.exe')
        studio.parent.mkdir()
        studio.write_bytes(b'MZ')
        Path('clipstudio-launch.sh').touch()
        # Both applications share a desktop, with distinct PIDs and exe mappings.
        client = """
import mmap, sys
with open(sys.argv[1], 'rb') as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ):
    print('ready', flush=True)
    sys.stdin.read()
"""
        with subprocess.Popen([sys.executable, '-I', '-c', client, studio],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as app:
            assert app.stdout.readline() == b'ready\n'
            hub = window('NORMAL', pid=app.pid, studio=True)
            notice = window(owner=hub, pid=app.pid, studio=True)
            orphan = window(pid=app.pid, studio=True)
            hub.configure(stack_mode=X.Above)
            d.sync()
            watcher = subprocess.Popen([sys.executable, '-I', 'csp-dialogs.py', studio])
            expect_stack([main, modal, orphan, hub, notice], watcher)
            main.configure(stack_mode=X.Above)
            expect_stack([orphan, hub, notice, main, modal])
            hub.configure(stack_mode=X.Above)
            expect_stack([orphan, main, modal, hub, notice], watcher)
            hub.destroy()
            d.sync()
            assert watcher.wait(timeout=3) == 0
        main.configure(stack_mode=X.Above)
        expect_stack([orphan, notice, main, modal])
        main.destroy()
        d.sync()
        assert helper.wait(timeout=3) == 0, 'helper failed on main window destruction'
        for child in (notice, orphan, modal):
            child.destroy()
        # Draw bypasses the Paint shortcut. The observer must follow each new
        # Paint window, even if Studio quits with the chooser still open.
        with subprocess.Popen([sys.executable, '-I', '-c', client, studio],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as app:
            assert app.stdout.readline() == b'ready\n'
            hub = window('NORMAL', pid=app.pid, studio=True)
            notice = window(owner=hub, pid=app.pid, studio=True)
            hub.configure(stack_mode=X.Above)
            watcher = subprocess.Popen([sys.executable, '-I', 'csp-dialogs.py', studio])
            expect_stack([hub, notice], watcher)
            for close_studio in (False, True):
                main = window('NORMAL')
                chooser = window(owner=main)
                main.configure(stack_mode=X.Above)
                expect_stack([hub, notice, main, chooser], watcher)
                if close_studio:
                    notice.destroy()
                    hub.destroy()
                    d.sync()
                    assert watcher.wait(timeout=3) == 0
                    main.configure(stack_mode=X.Above)
                    expect_stack([main, chooser], app)
                chooser.destroy()
                main.destroy()
                d.sync()
                # The observer releases Paint's lock on exit. A stale XID
                # must also exit immediately instead of claiming the next app.
                subprocess.run([sys.executable, '-I', '-c',
                                "import fcntl; fcntl.flock(open('csp-dialogs.py'), fcntl.LOCK_EX)"],
                               timeout=3, check=True)
                subprocess.run([*helper.args, str(main.id)], timeout=3, check=True)
        while d.pending_events():
            event = d.next_event()
            assert event.type not in (X.FocusIn, X.FocusOut, X.ButtonPress, X.ButtonRelease), event
        # A stale user.reg after winecfg may still indicate a virtual desktop.
        desktop.destroy()
        frame = root.create_window(0, 0, 640, 480, 0, X.CopyFromParent)
        frame.map()
        for parent in (root, frame):
            native = parent.create_window(0, 0, 320, 240, 0, X.CopyFromParent)
            native.set_wm_class('paint', 'CLIPStudioPaint.exe')
            native.set_wm_name('CLIP STUDIO PAINT')
            native.change_property(d.intern_atom('_NET_WM_PID'), Xatom.CARDINAL, 32, [os.getpid()])
            native.map()
            d.sync()
            subprocess.run(helper.args, timeout=3, check=True)
            native.destroy()
    print('ok: CLIP STUDIO, Draw and direct Paint dialogs, independent locks, focus, clicks and helper exit')


def run():
    for dep in ('bwrap', 'weston', 'Xwayland', 'python3'):
        if not shutil.which(dep):
            return print(f'skip: {dep} unavailable')
    installer = (Path(__file__).resolve().parents[1] / 'install.sh').resolve(strict=True)
    # Private PID and network namespaces isolate /proc and abstract X sockets.
    cmd = ['bwrap', '--unshare-all', '--new-session', '--die-with-parent',
           '--ro-bind', '/usr', '/usr', '--symlink', 'usr/bin', '/bin',
           '--symlink', 'usr/lib', '/lib', '--symlink', 'usr/lib64', '/lib64',
           '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/tmp', '--chdir', '/tmp',
           '--perms', '0700', '--dir', '/tmp/run', '--perms', '1777', '--dir', '/tmp/.X11-unix',
           '--ro-bind', __file__, '/dialogs.py', '--ro-bind', installer, '/install.sh',
           '--', 'weston', '--no-config', '--backend=headless', '--renderer=pixman',
           '--fake-seat', '--shell=kiosk-shell.so', '--', '/usr/bin/python3', '-I', '-c',
           "import runpy; runpy.run_path('/dialogs.py')['probe']()"]
    env = dict(PATH='/usr/bin', HOME='/tmp', XDG_RUNTIME_DIR='/tmp/run', LANG='C.UTF-8')
    result = subprocess.run(cmd, env=env, stdin=subprocess.DEVNULL, capture_output=True,
                            text=True, timeout=15)
    # Weston can exit successfully even if its child failed.
    if result.returncode and not result.stdout:
        return print('skip: cannot start isolated Weston:', result.stderr.strip().split('\n')[-1])
    status = result.stdout.strip().split('\n')[-1]
    if result.returncode or not status.startswith(('ok:', 'skip:')):
        sys.exit(result.stderr or 'dialog test failed')
    print(status)


if __name__ == '__main__':
    run()
