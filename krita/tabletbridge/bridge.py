"""Pans, zooms and rotates Krita's canvas with two fingers on the Tablet Bridge tablet, all at once,
the way a touchscreen does.

Tablet Bridge sends gestures to every app as trackpad events, and Krita only takes one trackpad
gesture at a time: a pinch can't also pan or rotate. So this plugin connects to Tablet Bridge as a
gesture client and claims the gestures while Krita wants them, that is while Krita is the active
app and the cursor is over a canvas. Tablet Bridge then sends the fingers' motion here instead of
trackpad events, and each frame is applied so that the image point under the fingers stays under
them. Over dockers, or with another app in front, gestures stay ordinary trackpad gestures.

The protocol is in docs/protocol.md of the Tablet Bridge repo ("Gesture clients"): JSON lines over
a Unix socket, positions in global screen points.
"""

import json
import math
import os

from krita import Extension, Krita
from PyQt5.QtCore import QObject, QPoint, QPointF, Qt, QTimer
from PyQt5.QtGui import QCursor
from PyQt5.QtNetwork import QLocalSocket
from PyQt5.QtWidgets import QApplication, QMdiArea, QWidget

SOCKET_PATH = os.path.expanduser("~/Library/Application Support/Tablet Bridge/gestures.sock")
CANVAS_CLASSES = {"KisOpenGLCanvas2", "KisQPainterCanvas"}
RECONNECT_MS = 2000
CLAIM_CHECK_MS = 100


class TabletBridgeExtension(Extension):
    def __init__(self, parent):
        super().__init__(parent)
        self.client = None

    def setup(self):
        self.client = Client(self)

    def createActions(self, window):
        pass


class Client(QObject):
    """The connection to Tablet Bridge, kept up while Krita runs."""

    def __init__(self, parent):
        super().__init__(parent)
        self.socket = QLocalSocket(self)
        self.socket.connected.connect(self._connected)
        self.socket.disconnected.connect(self._retry)
        self.socket.errorOccurred.connect(self._retry)
        self.socket.readyRead.connect(self._read)
        self.buffer = b""
        self.claiming = False
        self.view = None
        self.widget = None
        # The image point that stays under the fingers for the whole gesture. Pinning it once,
        # rather than each frame, keeps Krita's rounding of the view to whole pixels from adding
        # up and stalling slow pans.
        self.pinned = None
        # Movement received since the last redraw, merged into one.
        self.held = None
        # Converts the zoom wanted into what Canvas.setZoomLevel takes; learned as it goes, since
        # that can differ from what Canvas.zoomLevel reports.
        self.zoom_unit = 1.0
        # Which way Canvas.setRotation turns the view on screen; learned the same way.
        self.rotation_sign = 1

        self.reconnect = QTimer(self)
        self.reconnect.setSingleShot(True)
        self.reconnect.timeout.connect(self._connect)
        self.claim_check = QTimer(self)
        self.claim_check.timeout.connect(self._update_claim)
        self.claim_check.start(CLAIM_CHECK_MS)
        # Switching apps changes the claim right away, not at the next check.
        QApplication.instance().applicationStateChanged.connect(self._update_claim)
        self._connect()

    # Connection

    def _connect(self):
        if self.socket.state() == QLocalSocket.UnconnectedState:
            self.socket.connectToServer(SOCKET_PATH)

    def _retry(self, *_):
        # Tablet Bridge isn't running, or quit: try again quietly in a moment. Nothing half-read
        # from the old connection may run into the next one.
        self.buffer = b""
        self.view = self.widget = self.pinned = self.held = None
        if not self.reconnect.isActive():
            self.reconnect.start(RECONNECT_MS)

    def _connected(self):
        self.claiming = None  # unknown to this connection: tell it
        self._update_claim()

    def _update_claim(self, *_):
        if self.socket.state() != QLocalSocket.ConnectedState:
            return
        wanted = wants_gestures()
        if wanted != self.claiming:
            self.claiming = wanted
            self.socket.write((json.dumps({"t": "claim", "on": wanted}) + "\n").encode())
            self.socket.flush()

    def _read(self):
        self.buffer += bytes(self.socket.readAll())
        *lines, self.buffer = self.buffer.split(b"\n")
        for line in lines:
            try:
                self._handle(json.loads(line))
            except Exception:  # one bad frame must never break Krita
                pass
        # Everything that arrived together is applied as one change, so a busy Krita catches up
        # instead of falling behind.
        try:
            self._apply()
        except Exception:
            pass

    # Gestures

    def _handle(self, m):
        kind = m.get("t")
        if kind == "begin":
            self._apply()
            self.view, self.widget = active_canvas()
            self.held = None
            self.pinned = None
            if self.widget is not None:
                self.pinned = to_image(self.view).map(local(self.widget, m["x"], m["y"]))
        elif kind == "move":
            if self.held is None:
                self.held = m
            else:
                self.held = {"fx": self.held["fx"], "fy": self.held["fy"], "tx": m["tx"], "ty": m["ty"],
                             "s": self.held["s"] * m["s"], "r": self.held["r"] + m["r"]}
        elif kind == "end":
            self._apply()
            self.view = self.widget = self.pinned = None

    def _apply(self):
        m, self.held = self.held, None
        if m is None or self.pinned is None:
            return
        canvas = self.view.canvas()
        if m["s"] != 1:
            self._zoom(canvas, m["s"])
        if m["r"]:
            self._rotate(canvas, m["r"])
        # Move the view so the pinned image point is under the fingers. Krita takes the view's
        # position as an offset along the screen's axes (rotation and mirroring included), in
        # image pixels at the current zoom, so the correction is worked out on screen.
        fingers = local(self.widget, m["tx"], m["ty"])
        pinned_now = to_widget(self.view).map(self.pinned)
        scale = widget_per_image(self.view)
        canvas.setPreferredCenter(canvas.preferredCenter() - (fingers - pinned_now) / scale)

    def _rotate(self, canvas, degrees):
        before = canvas.rotation()
        on_screen = screen_angle(self.view)
        canvas.setRotation(before + self.rotation_sign * degrees)
        turned = (screen_angle(self.view) - on_screen + 180) % 360 - 180
        if turned * degrees < 0:
            self.rotation_sign = -self.rotation_sign
            canvas.setRotation(before + self.rotation_sign * degrees)

    def _zoom(self, canvas, factor):
        wanted = widget_per_image(self.view) * factor
        level = canvas.zoomLevel() * factor
        canvas.setZoomLevel(level * self.zoom_unit)
        off = widget_per_image(self.view) / wanted
        if abs(off - 1) > 0.005:
            learned = self.zoom_unit / off
            canvas.setZoomLevel(level * learned)
            # Only keep it if it worked: at Krita's zoom limits nothing will.
            if abs(widget_per_image(self.view) / wanted - 1) <= 0.005:
                self.zoom_unit = learned


def wants_gestures():
    """Krita is the active app and the cursor is over the canvas of the active document."""
    if QApplication.applicationState() != Qt.ApplicationActive:
        return False
    _, canvas = active_canvas()
    return canvas is not None and canvas_of(QApplication.widgetAt(QCursor.pos())) is canvas


def canvas_of(widget):
    while widget is not None and widget.metaObject().className() not in CANVAS_CLASSES:
        widget = widget.parentWidget()
    return widget


def active_canvas():
    """The active view and its canvas widget, as a pair: the canvas in the active document window."""
    window = Krita.instance().activeWindow()
    view = window.activeView() if window else None
    if view is None:
        return None, None
    qwindow = window.qwindow()
    area = qwindow.findChild(QMdiArea)
    root = area.activeSubWindow() if area is not None and area.activeSubWindow() is not None else qwindow
    for widget in root.findChildren(QWidget):
        if widget.metaObject().className() in CANVAS_CLASSES and widget.isVisible():
            return view, widget
    return None, None


def local(widget, x, y):
    """A global screen point in the widget's coordinates, keeping fractions of a point."""
    origin = widget.mapToGlobal(QPoint(0, 0))
    return QPointF(x - origin.x(), y - origin.y())


def to_image(view):
    """Canvas widget coordinates to image pixels."""
    to_canvas, _ = view.flakeToCanvasTransform().inverted()
    return to_canvas * view.flakeToImageTransform()


def to_widget(view):
    """Image pixels to canvas widget coordinates."""
    inverse, _ = to_image(view).inverted()
    return inverse


def screen_angle(view):
    """The direction of the image's x axis on screen, in degrees clockwise."""
    t = to_widget(view)
    a, b = t.map(QPointF(0, 0)), t.map(QPointF(1, 0))
    return math.degrees(math.atan2(b.y() - a.y(), b.x() - a.x()))


def widget_per_image(view):
    """How many canvas widget points one image pixel spans."""
    t = to_image(view)
    a, b = t.map(QPointF(0, 0)), t.map(QPointF(1, 0))
    return 1 / math.hypot(b.x() - a.x(), b.y() - a.y())
