#!/usr/bin/env python3
"""Isolated Qt Quick render + MPRIS exercise. Run with no arguments.

Only a private D-Bus, fake track, offscreen window, and temporary user
directories are used. No locker, seat, authenticator or real player.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
THEME = HERE.parent / 'lock-theme/end4-plasma/contents/lockscreen'


def isolated():
    with tempfile.TemporaryDirectory(prefix='end4-lock-qt-') as home:
        env = dict(os.environ, HOME=home, QT_QPA_PLATFORM='offscreen',
                   QT_QUICK_BACKEND='software', QSG_RHI_BACKEND='software',
                   QML_DISABLE_DISK_CACHE='1', XDG_RUNTIME_DIR=home + '/run',
                   QT_QPA_PLATFORMTHEME='generic', QT_ACCESSIBILITY='0', XDG_CURRENT_DESKTOP='',
                   XDG_DATA_HOME=home + '/data', XDG_CACHE_HOME=home + '/cache',
                   XDG_CONFIG_HOME=home + '/config', XDG_STATE_HOME=home + '/state')
        for key in ('DISPLAY', 'WAYLAND_DISPLAY', 'DBUS_SESSION_BUS_ADDRESS'):
            env.pop(key, None)
        Path(env['XDG_RUNTIME_DIR']).mkdir(mode=0o700)
        conf=Path(home)/'bus.conf'
        conf.write_text('<busconfig><type>session</type><listen>unix:tmpdir='+home+'/run</listen><auth>EXTERNAL</auth><policy context="default"><allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/></policy></busconfig>')
        return subprocess.call(['dbus-run-session', '--config-file='+str(conf), '--', sys.executable,
                                __file__, '--child'], env=env, timeout=35)


def run():
    from PyQt6.QtCore import QUrl, Qt
    from PyQt6.QtGui import QGuiApplication
    from PyQt6.QtQuick import QQuickView
    from PyQt6.QtQml import QQmlComponent, QQmlEngine
    from PyQt6.QtTest import QTest
    app = QGuiApplication([])
    engine = QQmlEngine()
    component = QQmlComponent(engine)
    base = QUrl.fromLocalFile(str(HERE / 'LockMaterialFixture.qml'))
    component.loadUrl(base, QQmlComponent.CompilationMode.Asynchronous)
    stop=time.monotonic()+12
    while component.isLoading() and time.monotonic()<stop:
        QTest.qWait(25)
    obj = component.create()
    if not obj:
        raise RuntimeError([e.toString() for e in component.errors()])
    view = QQuickView(engine, None)
    view.setContent(base, component, obj)
    view.show()

    def wait(test, label, timeout=5):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if test():
                print('PASS:', label, flush=True)
                return
            QTest.qWait(35)
        raise AssertionError(label)

    def items(item):
        yield item
        for child in item.childItems():
            yield from items(child)

    def match(prop, value):
        return next((i for i in items(obj) if i.property(prop) == value and i.isVisible()), None)

    def luma(rgb):
        v = [n / 255 for n in rgb]
        v = [n/12.92 if n <= .04045 else ((n+.055)/1.055)**2.4 for n in v]
        return sum(x*y for x,y in zip(v,(.2126,.7152,.0722)))

    def contrast(fg,bg):
        a,b = sorted((luma(fg),luma(bg)))
        return (b+.05)/(a+.05)

    def sample_label(label):
        from PyQt6.QtCore import QPointF
        from collections import Counter
        QTest.qWait(150)
        p=label.mapToScene(QPointF(0,0))
        img=view.grabWindow()
        counts=Counter(img.pixelColor(x,y).getRgb()[:3]
                       for x in range(max(0,int(p.x())),min(img.width(),int(p.x()+label.width())))
                       for y in range(max(0,int(p.y())),min(img.height(),int(p.y()+label.height()))))
        bg=counts.most_common(1)[0][0]
        return max(contrast(c,bg) for c,n in counts.items() if n>=3)

    failed=[]
    def check(fn):
        try: fn()
        except AssertionError as e:
            failed.append(str(e)); print("FAIL:",e,flush=True)

    def labels():
        from PyQt6.QtCore import QMetaObject, Q_ARG
        for mode in ('dark','light'):
            QMetaObject.invokeMethod(obj,'setPalette',Q_ARG('QVariant',mode))
            wait(lambda: match('text','24\u00b0') is not None, 'weather is visible')
            for text in ('24\u00b0','Cloudy'):
                ratio=sample_label(match('text',text))
                assert ratio >= 4.5, f'{mode} rendered {text} contrast {ratio:.2f}:1'
                print(f'PASS: {mode} rendered {text} contrast {ratio:.2f}:1')
        assert 0 < obj.property('auxWidth') < 240, 'weather capsule should fit content'
    check(labels)

    def playback():
        assert not obj.property('hasMedia'), 'empty player must be hidden'
        with subprocess.Popen([sys.executable, str(HERE/'fake_mpris_player.py')],
                              stdout=subprocess.DEVNULL,stderr=subprocess.PIPE) as p:
            try:
                wait(lambda: obj.property('hasMedia') and match('text','Harness Track'),
                     'running player exposes track')
                wait(lambda: match('text','Harness Artist'), 'running player exposes artist')
                def status():
                    return subprocess.run(['gdbus','call','--session','--dest','org.mpris.MediaPlayer2.end4test',
                        '--object-path','/org/mpris/MediaPlayer2','--method',
                        'org.freedesktop.DBus.Properties.Get','org.mpris.MediaPlayer2.Player','PlaybackStatus'],
                        capture_output=True,text=True).stdout
                assert "'Playing'" in status(), 'showing player must not pause it'
                from PyQt6.QtCore import QPointF
                play=next((i for i in items(obj) if i.isVisible() and i.property('objectName') == 'end4PlayPause'),None)
                assert play is not None, 'play/pause transport exists'
                QTest.qWait(150)
                media = match('objectName', 'end4Media')
                art = match('objectName', 'end4RoundArt')
                assert media is not None and art is not None, 'media uses a rounded art slot'
                my = media.mapToScene(QPointF(0, 0)).y()
                ay = art.mapToScene(QPointF(0, 0)).y()
                assert ay >= my-1 and ay+art.height() <= my+media.height()+1, f'art does not overflow the media row: {ay}+{art.height()} vs {my}+{media.height()}'
                assert art.property('radius') == art.height()/2, 'media artwork follows the round silhouette'
                assert play.height() <= media.height()+1, 'media controls stay inside the capsule'
                bg = play.property('background')
                assert bg.property('radius') == bg.height()/2, 'media control gets a round face'
                pos=play.mapToScene(QPointF(play.width()/2,play.height()/2)).toPoint()
                QTest.mouseClick(view,Qt.MouseButton.LeftButton,Qt.KeyboardModifier.NoModifier,pos)
                wait(lambda: "'Paused'" in status(), 'pointer transport pauses fake player')
                QTest.qWait(250)
                pos=play.mapToScene(QPointF(play.width()/2,play.height()/2)).toPoint()
                QTest.mouseClick(view,Qt.MouseButton.LeftButton,Qt.KeyboardModifier.NoModifier,pos)
                wait(lambda: "'Playing'" in status(),'pointer transport resumes fake player')
            finally:
                p.terminate()
                p.wait(timeout=3)
        wait(lambda: not obj.property('hasMedia'), 'gone player clears card')
    check(playback)
    def field():
        from PyQt6.QtCore import QPointF
        control = match('objectName','materialField')
        assert control is not None, 'KDE field must exist'
        control.forceActiveFocus()
        QTest.qWait(90)
        bg = control.property('background')
        assert bg.property('radius') == bg.height()/2, 'rounded painted field'
        pos = bg.mapToScene(QPointF(bg.width()/2,1)).toPoint()
        focused = view.grabWindow().pixelColor(pos)
        control.setProperty('showError', True)
        QTest.qWait(90)
        error = view.grabWindow().pixelColor(pos)
        assert focused != error, 'focus and error use the same boundary with different colors'
        assert bg == control.property('background'), 'no stacked error overlay'
        print('PASS: one rounded stock field background for focus and error')
    check(field)
    if failed: raise SystemExit('; '.join(failed))


if __name__ == '__main__':
    if len(sys.argv)==1: sys.exit(isolated())
    run()
