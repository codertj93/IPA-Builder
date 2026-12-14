"""用当前 Xcode 启动签名的测试运行器，经系统 USB 多路复用服务向选中的手机发送手势。"""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid


def read_exact(stream, count):
    data = bytearray()
    while len(data) < count:
        chunk = stream.recv(count - len(data))
        if not chunk:
            raise ConnectionError("USB 连接已关闭")
        data.extend(chunk)
    return bytes(data)


def mux(operation, **parameters):
    stream = socket.socket(socket.AF_UNIX)
    try:
        stream.settimeout(2)
        stream.connect("/var/run/usbmuxd")
        payload = plistlib.dumps(dict(MessageType=operation, ProgName="IPABuilder", **parameters))
        stream.sendall(struct.pack("<IIII", 16 + len(payload), 1, 8, 1) + payload)
        size, version, kind, tag = struct.unpack("<IIII", read_exact(stream, 16))
        if not (16 < size <= 1048576 and (version, kind, tag) == (1, 8, 1)):
            raise ConnectionError("USB 服务返回无效消息")
        return stream, plistlib.loads(read_exact(stream, size - 16))
    except BaseException:
        stream.close()
        raise


def usb_device(udid):
    stream, reply = mux("ListDevices")
    stream.close()
    def normalize(text):
        return text.lower().replace("-", "")

    ids = [entry["DeviceID"] for entry in reply["DeviceList"]
           if entry["Properties"].get("ConnectionType") == "USB"
           and normalize(entry["Properties"].get("SerialNumber", "")) == normalize(udid)]
    if len(ids) != 1:
        raise ConnectionError("没有找到当前选中手机的唯一 USB 连接")
    return ids[0]


def connect_usb(device_id, port):
    stream, result = mux("Connect", DeviceID=device_id, PortNumber=socket.htons(port))
    if result.get("Number") != 0:
        stream.close()
        raise ConnectionError("目标手机的控制端尚未监听")
    return stream


def destination_failure(device_id):
    """旧设备可能只有 USB 记录。仅在 Xcode 拒绝目的地后读取所选手机的系统版本。"""
    fallback = "当前 Xcode 无法在这台手机上启动控制端。请核对设备支持范围和信任状态。"
    try:
        with connect_usb(device_id, 62078) as stream:
            query = plistlib.dumps(dict(Request="GetValue", Label="IPABuilder", Key="ProductVersion"))
            stream.sendall(struct.pack(">I", len(query)) + query)
            size, = struct.unpack(">I", read_exact(stream, 4))
            if not 0 < size <= 65536:
                return fallback
            version = plistlib.loads(read_exact(stream, size)).get("Value", "")
        if not isinstance(version, str) or not re.fullmatch(r"[0-9]+(?:[.][0-9]+){0,3}", version):
            return fallback
        info = subprocess.run(["/usr/bin/xcodebuild", "-version"], capture_output=True, text=True, timeout=5)
        match = re.match(r"Xcode (27(?:[.][0-9]+)*)\b", info.stdout)
        if match and int(version.split(".")[0]) < 17:
            return f"手机运行 iOS {version}。Xcode {match[1]} 的真机调试要求 iOS 17 或更高版本，当前仅可观看实况。"
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.TimeoutExpired):
        return fallback
    return fallback


def request(connect, token, command):
    with connect() as stream:
        stream.settimeout(12)
        payload = json.dumps(dict(command, token=token), separators=(",", ":")).encode() + b"\n"
        if len(payload) > 4096:
            raise ValueError("手势消息过长")
        stream.sendall(payload)
        response = bytearray()
        while len(response) < 1024:
            chunk = stream.recv(1024 - len(response))
            if not chunk:
                raise ConnectionError("USB 连接已关闭")
            newline = chunk.find(b"\n")
            if newline >= 0:
                response.extend(chunk[:newline])
                return response.decode()
            response.extend(chunk)
        raise ValueError("控制端响应过长")


class PersistentClient:
    """复用单条 usbmuxd TCP 连接发送多条控制指令，断开时自动重建一次，消除逐次握手延迟。"""

    def __init__(self, connect, token):
        self._connect = connect
        self._token = token
        self._stream = None
        self._buffer = bytearray()

    def close(self):
        if self._stream is not None:
            with contextlib.suppress(OSError):
                self._stream.close()
            self._stream = None
        self._buffer.clear()

    def stop_if_connected(self):
        """回执超时后不能为发送停止命令再次连接，否则会再等待一次完整超时。"""
        if self._stream is not None:
            with contextlib.suppress(OSError, ValueError):
                self._stream.settimeout(1)
                self.send({"action": "stop"})

    def _ensure_stream(self):
        if self._stream is None:
            stream = self._connect()
            stream.settimeout(12)
            with contextlib.suppress(OSError):
                stream.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self._stream = stream
            self._buffer.clear()
        return self._stream

    def _send_once(self, payload):
        stream = self._ensure_stream()
        stream.sendall(payload)
        while True:
            newline = self._buffer.find(b"\n")
            if newline >= 0:
                reply = bytes(self._buffer[:newline]).decode()
                del self._buffer[:newline + 1]
                return reply
            if len(self._buffer) >= 1024:
                raise ValueError("控制端响应过长")
            chunk = stream.recv(4096)
            if not chunk:
                raise ConnectionError("USB 连接已关闭")
            self._buffer.extend(chunk)

    def send(self, command):
        payload = json.dumps(dict(command, token=self._token), separators=(",", ":")).encode() + b"\n"
        if len(payload) > 4096:
            raise ValueError("手势消息过长")
        reused = self._stream is not None
        try:
            return self._send_once(payload)
        except OSError:
            self.close()
            # 回执丢失时手机可能已执行手势，重发会造成二次点击或重复输入。
            if command.get("action") != "ping":
                raise ConnectionError("操控回执中断，请核对手机状态后重新连接。")
            if not reused:
                raise
            return self._send_once(payload)


def cleanup_stale_workdirs(root=Path("/tmp"), max_age_seconds=7200):
    """清理异常强退残留的 /tmp/ipabuilder-wired-* 临时构建目录，避免磁盘泄漏。"""
    now = time.time()
    try:
        entries = list(root.glob("ipabuilder-wired-*"))
    except OSError:
        return
    for entry in entries:
        if not entry.is_dir():
            continue
        with contextlib.suppress(OSError):
            if now - entry.stat().st_mtime > max_age_seconds:
                shutil.rmtree(entry, ignore_errors=True)


def emit(state, message=""):
    print(json.dumps({"state": state, "message": message}, ensure_ascii=False), flush=True)


def prepare(directory):
    source = Path(__file__).resolve().parent
    project = directory / "DeviceControlProbe.xcodeproj"
    project.mkdir()
    shutil.copyfile(source / "Runner.pbxproj", project / "project.pbxproj")
    shutil.copyfile(source / "Runner.swift", directory / "Runner.swift")
    return project


def signing_arguments(team: str) -> list[str]:
    """调试运行器只使用本地已有的签名资源。"""
    if not team:
        return []
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("请选择有效的 Xcode 开发团队")
    args = ["DEVELOPMENT_TEAM=" + team,
            "PRODUCT_BUNDLE_IDENTIFIER=com.ipabuilder.devicecontrol.t" + team.lower()]
    return args


def build_failure(log: str) -> str:
    """将构建日志归纳成用户可执行的操作，不在实况工具栏展示路径和原始日志。"""
    # Xcode 会把启动错误包装成安装或启动失败，底层原因和诊断工具自身的错误分属不同行。
    text = log.lower()
    if "developer app certificate is not trusted" in text:
        return "操控端已安装。请在手机「设置 → 通用 → VPN 与设备管理」核对并信任对应开发者后重试。"
    if "root install style is not supported" in text:
        return "此设备不支持 Xcode 选择的安装方式，请使用标准 App 安装。"
    if "profile has not been explicitly trusted" in text:
        return "iOS 拒绝启动操控端，请检查开发者信任、签名和权限。"
    for keys, message in [
        (("no accounts", "no account for team", "session has expired", "log in again", "authentication failed"),
         "请在 Xcode 设置的账户中重新登录所选团队，再尝试签名。"),
        (("not registered", "doesn't include the currently selected device", "does not have any devices"),
         "所选团队未包含这台手机。请选择已登记的团队，或先在 Xcode 登记设备。"),
        (("no signing certificate", "private key is missing"),
         "请在 Xcode 账户中为所选团队配置 Apple Development 证书和私钥。"),
        (("developer mode is disabled", "developer mode disabled"), "请在手机上开启开发者模式。"),
        (("device is locked", "device locked", "passcode protected"), "请解锁手机后重试。"),
        (("failed to register bundle identifier", "not available for development"),
         "无法注册操控端标识，请检查所选团队的标识注册权限。"),
        (("no profiles for", "no provisioning profiles found"),
         "Xcode 未找到匹配当前操控端的本地开发描述文件。"),
        (("doesn't include signing certificate", "does not include signing certificate"),
         "本地描述文件与开发证书不匹配。"),
        (("has expired", "profile expired"), "本地签名资源已过期。"),
        (("failed to install or launch",), "XCTest 未能安装或启动测试运行器。"),
        (("failed to install", "unable to install"), "操控端安装失败，请检查手机上的安装提示。"),
        (("failed to launch", "unable to launch"), "操控端启动失败，请检查设备信任与开发者模式。")
    ]:
        if any(key in text for key in keys):
            return message
    return "XCTest 未能建立操控会话，实况仍可观看。"


def terminate_job(job):
    """会话取消时同步回收当前阶段的工具及其子进程。"""
    if job.poll() is not None:
        return
    with contextlib.suppress(ProcessLookupError):
        os.killpg(job.pid, signal.SIGTERM)
    try:
        job.wait(timeout=5)
    except subprocess.TimeoutExpired:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(job.pid, signal.SIGKILL)
        job.wait()


def run_stage(args, timeout, device_id):
    """隔离构建和标准安装的日志，避免把一个阶段的错误误归到下一个阶段。"""
    with tempfile.TemporaryFile() as log:
        job = subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            if job.wait(timeout=timeout) == 0:
                return
        except subprocess.TimeoutExpired as error:
            raise TimeoutError("构建或安装超时，请解锁手机并检查 USB 连接。") from error
        finally:
            terminate_job(job)
        log.seek(max(0, log.tell() - 65536))
        output = log.read().decode(errors="replace")
        if "unable to find a device matching" in output.lower():
            raise RuntimeError(destination_failure(device_id))
        raise RuntimeError(build_failure(output))


def prepare_installed_test(products, team, environment):
    """按照 xcodebuild.xctestrun 的 UseDestinationArtifacts 约定使用已安装的测试宿主。"""
    manifests = list(products.glob("*.xctestrun"))
    if len(manifests) != 1:
        raise ValueError("没有找到唯一的 XCTest 运行配置。")
    manifest = manifests[0]
    config = plistlib.loads(manifest.read_bytes())
    configurations = config.get("TestConfigurations", [])
    if len(configurations) != 1 or len(configurations[0].get("TestTargets", [])) != 1:
        raise ValueError("XCTest 运行配置不匹配。")
    target = configurations[0]["TestTargets"][0]
    app = products / "Debug-iphoneos" / "DeviceControlProbe-Runner.app"
    identifier = "com.ipabuilder.devicecontrol.t" + team.lower() + ".xctrunner"
    relative = "PlugIns/DeviceControlProbe.xctest"
    if (not (app / relative).is_dir() or target.get("TestHostBundleIdentifier") != identifier
            or plistlib.loads((app / "Info.plist").read_bytes()).get("CFBundleIdentifier") != identifier):
        raise ValueError("构建产物与所选操控端不一致，已取消安装。")
    for key in ("TestHostPath", "TestBundlePath", "UITargetAppPath", "DependentProductPaths"):
        target.pop(key, None)
    # 实况已有独立视频流，无需在测试报告中保留自动截图。
    target.update(SystemAttachmentLifetime="keepNever", UseDestinationArtifacts=True, TestHostBundleIdentifier=identifier,
                  TestBundleDestinationRelativePath="__TESTHOST__/" + relative,
                  UITargetAppBundleIdentifier="com.apple.springboard")
    target.setdefault("EnvironmentVariables", {}).update(environment)
    manifest.write_bytes(plistlib.dumps(config))
    return app, manifest


HELPER_BUILD = "6"
HELPER_NAME = "IPA 助手"


def brand_runner(app: Path, device_id: int) -> None:
    """Xcode 会单独生成宿主，测试包的名称和图标不会自动传递给它。仅重签本次构建的宿主。"""
    info_path = app / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    prefix = app.parent / "runner-cert-"
    run_stage(["/usr/bin/codesign", "-d", "--extract-certificates=" + str(prefix), str(app)], 10, device_id)
    # codesign 用证书指纹选择 Xcode 已选定的同一签名身份，避免按显示名误选同名证书。
    identity = hashlib.sha1(Path(str(prefix) + "0").read_bytes()).hexdigest()
    for icon in ("Helper60@2x.png", "Helper60@3x.png", "Helper76@2x.png", "Helper83.5@2x.png"):
        shutil.copyfile(Path(__file__).with_name(icon), app / icon)
    info.update(CFBundleDisplayName=HELPER_NAME, CFBundleName=HELPER_NAME, CFBundleVersion=HELPER_BUILD)
    info["CFBundleIcons"] = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["Helper60"]}}
    info["CFBundleIcons~ipad"] = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["Helper60", "Helper76", "Helper83.5"]}}
    info_path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    run_stage(["/usr/bin/codesign", "--force", "--sign", identity, "--preserve-metadata=identifier,entitlements,flags",
               "--timestamp=none", str(app)], 45, device_id)
    run_stage(["/usr/bin/codesign", "--verify", "--strict", "--deep", str(app)], 15, device_id)


def compatible_runner(apps, identifier: str) -> bool:
    """仅复用该团队的已知测试宿主版本，不以应用显示名猜测设备上的目标。"""
    if not isinstance(apps, list) or len(apps) != 1 or not isinstance(apps[0], dict):
        return False
    app = apps[0]
    return (app.get("bundleIdentifier") == identifier and app.get("builtByDeveloper") is True
            and app.get("version") == "1.0" and str(app.get("bundleVersion")) == HELPER_BUILD)


def existing_test(directory, udid, team, environment):
    """每次生成新的会话配置，不缓存运行器密钥，也不信任上次连接的设备快照。"""
    identifier = "com.ipabuilder.devicecontrol.t" + team.lower() + ".xctrunner"
    try:
        result = subprocess.run(["/usr/bin/xcrun", "devicectl", "device", "info", "apps",
                                 "--device", udid, "--bundle-id", identifier, "--timeout", "6", "-q", "-j", "-"],
                                capture_output=True, timeout=9)
    except subprocess.TimeoutExpired as error:
        raise TimeoutError("检查手机超时，请解锁手机并检查连接。") from error
    if result.returncode:
        raise ConnectionError("无法读取手机上的操控助手，请解锁手机并确认已信任这台 Mac。")
    apps = json.loads(result.stdout)["result"]["apps"]
    if not isinstance(apps, list) or len(apps) > 1:
        raise ValueError("无法确认手机上的助手版本，请重新连接。")
    if apps and not compatible_runner(apps, identifier):
        app = apps[0]
        if (not isinstance(app, dict) or app.get("bundleIdentifier") != identifier
                or app.get("builtByDeveloper") is not True or app.get("version") != "1.0"
                or str(app.get("bundleVersion")) not in {"1", "2", "3", "4", "5"}):
            raise ValueError("手机上的助手版本与当前工作台不兼容，未覆盖安装。")
        return None, True
    if not apps:
        return None, False
    target = dict(SystemAttachmentLifetime="keepNever", IsUITestBundle=True, IsXCTRunnerHostedTestBundle=True,
                  TestBundleName="DeviceControlProbe", BlueprintName="DeviceControlProbe",
                  TestingEnvironmentVariables={}, EnvironmentVariables=environment,
                  UseDestinationArtifacts=True, TestHostBundleIdentifier=identifier,
                  TestBundleDestinationRelativePath="__TESTHOST__/PlugIns/DeviceControlProbe.xctest",
                  UITargetAppBundleIdentifier="com.apple.springboard")
    manifest = directory / "Control.xctestrun"
    manifest.write_bytes(plistlib.dumps({"DeviceControlProbe": target, "__xctestrun_metadata__": {"FormatVersion": 1}}))
    return manifest, False


def control(project, destination, token, port, connect, team, apps, stopping, device_id=None, allow_install=False):
    environment = dict(IPA_CONTROL_TOKEN=token, IPA_CONTROL_PORT=str(port), IPA_CONTROL_APPS=",".join(apps))
    derived = project.parent / "Build"
    common = ["-destination", destination, "-destination-timeout", "8", "-parallel-testing-enabled", "NO",
              "-derivedDataPath", str(derived)]
    project_args = ["-project", str(project), "-scheme", "DeviceControlProbe"]
    env = os.environ.copy()
    if device_id is None:
        env.update({"TEST_RUNNER_" + key: value for key, value in environment.items()})
        args = ["/usr/bin/xcodebuild", "test"] + project_args + common
    else:
        udid = destination.removeprefix("platform=iOS,id=")
        manifest, updating = existing_test(project.parent, udid, team, environment)
        if manifest is None:
            if not allow_install:
                emit("needsInstall", "update" if updating else "install")
                return
            emit("progress", "正在准备 IPA 助手")
            run_stage(["/usr/bin/xcodebuild", "build-for-testing"] + project_args + common
                      + signing_arguments(team), 120, device_id)
            app, manifest = prepare_installed_test(derived / "Build/Products", team, environment)
            brand_runner(app, device_id)
            if usb_device(udid) != device_id:
                raise ConnectionError("USB 设备连接发生变化，请重新开始操控。")
            # Xcode 27 对独立测试宿主可能选择仅限内部系统的安装模式，显式走标准 App 安装。
            emit("progress", "正在安装 IPA 助手")
            run_stage(["/usr/bin/xcrun", "devicectl", "device", "install", "app", "--device", udid,
                       str(app), "--timeout", "30"], 40, device_id)
        emit("progress", "正在连接手机")
        if usb_device(udid) != device_id:
            raise ConnectionError("USB 连接已更换，未启动操控端。")
        args = ["/usr/bin/xcodebuild", "test-without-building", "-xctestrun", str(manifest)] + common
    with tempfile.TemporaryFile() as log:
        job = subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT, env=env, start_new_session=True)
        client = PersistentClient(connect, token)
        ready = False
        try:
            deadline = time.monotonic() + 60
            while not stopping.is_set() and time.monotonic() < deadline:
                if job.poll() is not None:
                    log.seek(max(0, log.tell() - 32768))
                    output = log.read().decode(errors="replace")
                    if "unable to find a device matching" in output.lower():
                        raise RuntimeError(destination_failure(device_id) if device_id is not None else "Xcode 未找到测试目的地")
                    raise RuntimeError(build_failure(output))
                if b"device is locked" in os.pread(log.fileno(), 8192, max(0, log.tell() - 8192)).lower():
                    raise RuntimeError("请解锁手机后重试。")
                try:
                    ready = client.send({"action": "ping"}) == "OK"
                except (OSError, ValueError):
                    pass
                if ready:
                    break
                stopping.wait(0.4)
            if stopping.is_set():
                return
            if not ready:
                raise TimeoutError("等待手机控制端启动超时")
            emit("ready")
            while not stopping.is_set():
                if not select.select([sys.stdin], [], [], 5)[0]:
                    if client.send({"action": "ping"}) != "OK":
                        raise ConnectionError("控制会话失去响应")
                    continue
                line = sys.stdin.buffer.readline(4097)
                if not line:
                    return
                command = json.loads(line)
                if command.get("action") == "stop":
                    return
                if command.get("action") not in ("tap", "hold", "drag"):
                    raise ValueError("不支持的操控手势")
                result = client.send(command)
                if result != "OK":
                    raise RuntimeError(result)
                else:
                    emit("ack")
        finally:
            if ready:
                client.stop_if_connected()
            client.close()
            terminate_job(job)


def main():
    udid, team = sys.argv[1:3]
    if not re.fullmatch(r"(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-?[a-fA-F0-9]{16})", udid):
        raise ValueError("当前设备缺少有效的硬件 UDID")
    # USB 序列号不带连字符，Xcode 的真机目的地要求规范格式。
    if len(udid) == 24:
        udid = udid[:8] + "-" + udid[8:]
    if len(udid) == 25:
        udid = udid.upper()
    if not team:
        raise ValueError("请先在 Xcode 登录开发团队，再选择操控端签名团队。")
    signing_arguments(team)
    device_id = usb_device(udid)
    port = 49152 + secrets.randbelow(16384)
    token = str(uuid.uuid4())
    stop = threading.Event()
    def end_session(*_):
        stop.set()
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, end_session)
    signal.signal(signal.SIGINT, end_session)

    def connect():
        return connect_usb(device_id, port)

    allow_install = sys.argv[3:4] == ["--install"]
    offset = 4 if allow_install else 3
    apps = [item for item in sys.argv[offset:offset + 512] if re.fullmatch(r"[\w.-]{1,255}", item)]
    cleanup_stale_workdirs()
    with tempfile.TemporaryDirectory(prefix="ipabuilder-wired-", dir="/tmp") as directory:
        control(prepare(Path(directory)), "platform=iOS,id=" + udid, token, port, connect, team, apps, stop, device_id, allow_install)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError, KeyError, RuntimeError, plistlib.InvalidFileException) as error:
        emit("failed", str(error))
        sys.exit(1)
