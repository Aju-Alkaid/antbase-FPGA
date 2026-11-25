import sys
import time

from PyQt6.QtCore import QObject, QThread, QTimer, pyqtSignal, pyqtSlot
from PyQt6.QtWidgets import QApplication

from tools.stereo_protocol import CaptureError, ProtocolError, StereoSession

from .view import StereoView


REQUEST_TIMEOUT = 3.0
HEARTBEAT_INTERVAL_MS = 3000
SOURCE_LABELS = {
    "mock": "模拟模式（mock）",
    "replay": "网络回放（replay）",
    "pl-test": "PL 测试图样（pl-test）",
}


class SessionWorker(QObject):
    connected = pyqtSignal(str, str, bool)
    captured = pyqtSignal(object, object, object, float)
    capture_rejected = pyqtSignal(str)
    disconnected = pyqtSignal()
    failed = pyqtSignal(str)
    stopped = pyqtSignal()

    def __init__(self):
        super().__init__()
        self.session = None
        self.heartbeat = QTimer(self)
        self.heartbeat.setInterval(HEARTBEAT_INTERVAL_MS)
        self.heartbeat.timeout.connect(self.ping)

    @pyqtSlot(str, int)
    def open_session(self, host, port):
        try:
            self.session = StereoSession.connect(host, port, REQUEST_TIMEOUT)
        except (OSError, ProtocolError) as exc:
            self.report_failure("连接失败", exc)
            return
        self.heartbeat.start()
        self.connected.emit(self.session.version, self.session.mode, self.session.hardware_ready)

    @pyqtSlot()
    def capture(self):
        if self.session is None:
            return
        started = time.monotonic()
        try:
            capture_id, left, right = self.session.capture()
        except CaptureError as exc:
            self.capture_rejected.emit(exc.code)
            return
        except (OSError, ProtocolError) as exc:
            self.report_failure("采集失败", exc)
            return
        self.captured.emit(capture_id, left, right, (time.monotonic() - started) * 1000)

    @pyqtSlot()
    def ping(self):
        if self.session is None:
            return
        try:
            self.session.ping()
        except (OSError, ProtocolError) as exc:
            self.report_failure("连接中断", exc)

    def release_session(self):
        self.heartbeat.stop()
        if self.session is not None:
            self.session.close()
            self.session = None

    def report_failure(self, operation, error):
        self.release_session()
        self.failed.emit(f"{operation}：{error}")

    @pyqtSlot()
    def close_session(self):
        self.release_session()
        self.disconnected.emit()

    @pyqtSlot()
    def stop(self):
        self.release_session()
        self.stopped.emit()


class StereoWindow(StereoView):
    open_requested = pyqtSignal(str, int)
    capture_requested = pyqtSignal()
    close_requested = pyqtSignal()
    stop_requested = pyqtSignal()

    def __init__(self):
        super().__init__()
        self.state = "disconnected"
        self.connection_detail = ""
        self.closing = False
        self.thread = QThread(self)
        self.worker = SessionWorker()
        self.worker.moveToThread(self.thread)
        self.open_requested.connect(self.worker.open_session)
        self.capture_requested.connect(self.worker.capture)
        self.close_requested.connect(self.worker.close_session)
        self.stop_requested.connect(self.worker.stop)
        self.worker.connected.connect(self.on_connected)
        self.worker.captured.connect(self.on_captured)
        self.worker.capture_rejected.connect(self.on_capture_rejected)
        self.worker.disconnected.connect(self.on_disconnected)
        self.worker.failed.connect(self.on_error)
        self.worker.stopped.connect(self.thread.quit)
        self.thread.finished.connect(self.worker.deleteLater)
        self.thread.finished.connect(self.close)
        self.connect_button.clicked.connect(self.toggle_connection)
        self.capture_button.clicked.connect(self.capture_once)
        self.update_state("disconnected", "输入服务地址并连接")
        self.thread.start()

    def update_state(self, state, detail):
        self.state = state
        self.set_state(state, detail)

    @pyqtSlot()
    def toggle_connection(self):
        if self.state == "connected":
            self.update_state("disconnecting", "正在关闭 TCP 连接")
            self.close_requested.emit()
        elif self.state in ("disconnected", "error"):
            host = self.host_input.text().strip()
            if not host:
                self.update_state("error", "请输入服务地址")
                self.host_input.setFocus()
                return
            port = self.port_input.value()
            self.clear_capture()
            self.update_state("connecting", f"正在连接 {host}:{port}")
            self.open_requested.emit(host, port)

    @pyqtSlot()
    def capture_once(self):
        if self.state == "connected":
            self.update_state("capturing", f"{self.connection_detail} · 正在接收并校验左右图像")
            self.capture_requested.emit()

    @pyqtSlot(str, str, bool)
    def on_connected(self, version, mode, hardware_ready):
        if not self.closing:
            readiness = "就绪" if hardware_ready else "未接入"
            self.connection_detail = f"服务 v{version} · {SOURCE_LABELS[mode]} · 硬件{readiness}"
            self.update_state("connected", self.connection_detail)

    @pyqtSlot(object, object, object, float)
    def on_captured(self, capture_id, left, right, elapsed_ms):
        if not self.closing:
            self.show_capture(capture_id, left, right, elapsed_ms)
            self.update_state("connected", self.connection_detail)

    @pyqtSlot(str)
    def on_capture_rejected(self, code):
        if not self.closing:
            self.update_state("connected", f"{self.connection_detail} · 采集失败（{code}），可重试")

    @pyqtSlot()
    def on_disconnected(self):
        if not self.closing:
            self.update_state("disconnected", "TCP 连接已关闭")

    @pyqtSlot(str)
    def on_error(self, message):
        if not self.closing:
            self.update_state("error", message)

    def closeEvent(self, event):
        if not self.thread.isRunning():
            event.accept()
            return
        event.ignore()
        if not self.closing:
            self.closing = True
            self.update_state("disconnecting", "正在退出")
            self.stop_requested.emit()


def main():
    if sys.argv[1:2] == ["offline"]:
        from .offline import main as offline_main

        return offline_main(sys.argv[2:])

    app = QApplication(sys.argv)
    window = StereoWindow()
    window.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
