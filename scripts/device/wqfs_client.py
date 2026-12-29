#!/usr/bin/env python3
# wqfs_client.py - host-side client for WQFileBrowser's localhost PC debug API.
#
# This file is part of WQFileBrowser (GPL-3.0); see testapp/filebrowser/LICENSE.
#
# The iPad app listens on 127.0.0.1:8787 (loopback only) and requires the random
# token shown on its "PC 调试接口" screen. From a PC, reach it over USB with:
#
#   .\.venv\Scripts\python.exe -m pymobiledevice3 usbmux forward 8787 8787
#
# and/or let this client manage the forwarder for you with --usb. Python 3
# standard library only.

from __future__ import annotations

import argparse
import http.client
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 8787
TOKEN_ENV = "WQFS_TOKEN"
MAX_BODY_BYTES = 128 * 1024 * 1024  # matches the server's 128 MiB limit
DEFAULT_LIMIT = 1000
DEFAULT_LOG_TAIL = 200
DEFAULT_TIMEOUT = 600.0
LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "::1"}


# ---------------------------------------------------------------------------
# Errors
# ---------------------------------------------------------------------------


class ClientError(Exception):
    """A local problem (bad arguments, connection failure, I/O error)."""


class ApiError(ClientError):
    """The server answered with an HTTP error or a JSON {ok:false} payload."""

    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


# ---------------------------------------------------------------------------
# Argument helpers
# ---------------------------------------------------------------------------


def nonneg_int(text: str) -> int:
    try:
        value = int(text, 10)
    except ValueError:
        raise argparse.ArgumentTypeError("需要非负整数：%r" % (text,)) from None
    if value < 0:
        raise argparse.ArgumentTypeError("需要非负整数：%r" % (text,))
    return value


def port_number(text: str) -> int:
    try:
        value = int(text, 10)
    except ValueError:
        raise argparse.ArgumentTypeError("端口必须是 1-65535 的整数：%r" % (text,)) from None
    if value < 1 or value > 65535:
        raise argparse.ArgumentTypeError("端口必须是 1-65535 的整数：%r" % (text,))
    return value


def timeout_seconds(text: str) -> float:
    try:
        value = float(text)
    except ValueError:
        raise argparse.ArgumentTypeError("超时必须是 >= 0 的秒数：%r" % (text,)) from None
    if value < 0:
        raise argparse.ArgumentTypeError("超时必须是 >= 0 的秒数：%r" % (text,))
    return value


def add_common_options(parser: argparse.ArgumentParser, suppress_defaults: bool) -> None:
    """Add global options. With suppress_defaults=True they may follow a
    subcommand (e.g. `search foo --json`); without it they work before it."""

    def default(value):
        return argparse.SUPPRESS if suppress_defaults else value

    parser.add_argument("--host", default=default(DEFAULT_HOST),
                        help="服务端地址（默认 127.0.0.1；--usb 只支持本机回环地址）")
    parser.add_argument("--port", type=port_number, default=default(DEFAULT_PORT),
                        help="服务端端口（默认 8787，同时用于 USB 转发）")
    parser.add_argument("--token", default=default(None),
                        help="访问 Token；默认读取环境变量 %s" % TOKEN_ENV)
    parser.add_argument("--usb", action="store_true", default=default(False),
                        help="需要时自动启动 pymobiledevice3 USB 端口转发")
    parser.add_argument("--udid", default=default(None),
                        help="设备 UDID（可选，仅与 --usb 一起使用）")
    parser.add_argument("--json", dest="json_output", action="store_true",
                        default=default(False), help="输出 JSON（错误也以 JSON 写入 stderr）")
    parser.add_argument("--timeout", type=timeout_seconds, default=default(DEFAULT_TIMEOUT),
                        help="HTTP 超时秒数，0 表示不限（默认 600）")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="wqfs_client.py",
        description="WQFileBrowser PC 调试客户端（USB 端口转发 + Token 认证）",
        epilog=(
            "示例：\n"
            "  wqfs_client.py --usb --token <TOKEN> ping\n"
            "  wqfs_client.py --usb --token <TOKEN> search 微信 --scope all --limit 200\n"
            "  wqfs_client.py --usb --token <TOKEN> list /private/var/mobile/Containers/Data/Application/<UUID>/Documents\n"
            "  wqfs_client.py --usb --token <TOKEN> read <remote> --out .\\local.bin\n"
            "  wqfs_client.py --usb --token <TOKEN> write <remote> --file .\\local.bin\n"
            "  wqfs_client.py --usb --token <TOKEN> sync-names\n"
            "Token 也可放在环境变量 WQFS_TOKEN。全局选项既可写在子命令前，也可写在子命令后。"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    add_common_options(parser, suppress_defaults=False)
    sub = parser.add_subparsers(dest="command", metavar="<command>", required=True)

    def command(name: str, help_text: str) -> argparse.ArgumentParser:
        child = sub.add_parser(
            name,
            help=help_text,
            description=help_text,
            formatter_class=argparse.RawDescriptionHelpFormatter,
        )
        add_common_options(child, suppress_defaults=True)
        return child

    command("ping", "检查服务是否可用，并查看端口与索引摘要")
    command("containers", "列出可访问的容器（标题、类型、标识、关键词）")

    p = command("search", "按关键词搜索容器与文件")
    p.add_argument("query", help="搜索关键词；空字符串 '' 匹配全部")
    p.add_argument("--content", action="store_true", help="额外扫描小文本文件内容（较慢）")
    p.add_argument("--scope", choices=("all", "containers", "files"), default="all",
                   help="搜索范围（默认 all）")
    p.add_argument("--limit", type=nonneg_int, default=DEFAULT_LIMIT,
                   help="文件结果上限；0 表示不限（默认 %(default)s）")

    p = command("list", "列出某个目录")
    p.add_argument("path", help="设备上的绝对路径")

    p = command("read", "读取文件（二进制安全）")
    p.add_argument("path", help="设备上的绝对文件路径")
    p.add_argument("--out", metavar="FILE",
                   help="保存到本地文件（原子替换）；省略或 '-' 时写原始字节到 stdout")

    p = command("write", "写入文件（不创建缺失的父目录）")
    p.add_argument("path", help="设备上的绝对文件路径")
    group = p.add_mutually_exclusive_group(required=True)
    group.add_argument("--file", metavar="FILE", help="从本地文件读取内容")
    group.add_argument("--stdin", action="store_true", help="从标准输入读取内容")
    group.add_argument("--content", metavar="STR", help="直接写入 UTF-8 字符串（可为空字符串 ''）")

    p = command("mkdir", "创建目录（不创建缺失的父目录）")
    p.add_argument("path", help="设备上的绝对目录路径")

    p = command("delete", "递归删除文件或目录（拒绝删除容器根）")
    p.add_argument("path", help="设备上的绝对路径")

    p = command("rename", "在同一目录内重命名")
    p.add_argument("path", help="设备上的绝对路径")
    p.add_argument("new_name", metavar="NEWNAME", help="新名称（单个路径组件，不能包含 /）")

    p = command("copy", "复制文件或目录（支持跨容器）")
    p.add_argument("source", help="源绝对路径")
    p.add_argument("destination", help="目标绝对路径（完整路径，必须不存在）")

    p = command("move", "移动文件或目录（跨容器时复制后删除源）")
    p.add_argument("source", help="源绝对路径")
    p.add_argument("destination", help="目标绝对路径（完整路径，必须不存在）")

    p = command("aliases", "查看或设置容器别名")
    p.add_argument("--set", action="append", metavar="KEY=VALUE", default=None,
                   help="设置别名（可重复）；KEY 可为标识符或容器完整路径，VALUE 为空表示删除")
    p.add_argument("--replace", action="store_true",
                   help="用 --set 的别名表整体替换现有别名（默认合并）")

    p = command("logs", "查看 App 调试日志（Documents/wqfs-debug.log）")
    p.add_argument("--tail", type=nonneg_int, default=DEFAULT_LOG_TAIL,
                   help="返回最后 N 行；0 表示全部（最多 5000 行，默认 %(default)s）")

    p = command("files", "分页列出索引中的所有文件")
    p.add_argument("--limit", type=nonneg_int, default=DEFAULT_LIMIT,
                   help="本页上限；0 表示不限（默认 %(default)s）")
    p.add_argument("--offset", type=nonneg_int, default=0, help="起始偏移（默认 0）")

    p = command("index", "查看索引摘要；--rebuild 强制重建容器与文件索引")
    p.add_argument("--rebuild", action="store_true", help="清空并重建索引（可能耗时）")

    p = command("sync-names", "从 pymobiledevice3 apps list 生成别名并上传（需 Token）")
    p.add_argument("--app-type", default="Any",
                   help="传给 apps list --type 的值：Any/User/System/Hidden（默认 Any）")
    p.add_argument("--overwrite", action="store_true",
                   help="覆盖已有同名别名（默认只补充缺失的键）")
    p.add_argument("--include-apple", action="store_true",
                   help="也导入 com.apple.* 的 App 与 App Group（默认跳过，保留内置名称）")
    p.add_argument("--dry-run", action="store_true", help="只解析并显示将新增的别名，不上传")

    return parser


# ---------------------------------------------------------------------------
# Local output helpers
# ---------------------------------------------------------------------------


def configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")  # type: ignore[attr-defined]
        except (AttributeError, ValueError, OSError):
            pass


def print_json(payload) -> None:
    print(json.dumps(payload, ensure_ascii=False, indent=2))


def format_size(value) -> str:
    try:
        size = float(value)
    except (TypeError, ValueError):
        return "-"
    if size < 0:
        return "-"
    units = ["B", "KiB", "MiB", "GiB", "TiB"]
    index = 0
    while size >= 1024.0 and index < len(units) - 1:
        size /= 1024.0
        index += 1
    if index == 0:
        return "%d B" % int(size)
    return "%.1f %s" % (size, units[index])


def format_mtime(entry: dict) -> str:
    unix = entry.get("modificationDateUnix")
    if isinstance(unix, (int, float)):
        try:
            return time.strftime("%Y-%m-%d %H:%M", time.localtime(unix))
        except (OverflowError, OSError, ValueError):
            pass
    iso = entry.get("modificationDate")
    if isinstance(iso, str) and iso:
        return iso[:16].replace("T", " ")
    return "-"


def entry_kind(entry: dict) -> str:
    if entry.get("isSymlink"):
        return "l"
    if entry.get("isDirectory"):
        return "d"
    if entry.get("isUnknown"):
        return "?"
    return "f"


def print_entry_line(entry: dict, include_path: bool = False) -> None:
    kind = entry_kind(entry)
    size = "-" if kind == "d" else format_size(entry.get("size", 0))
    mtime = format_mtime(entry)
    label = entry.get("path", "") if include_path else entry.get("name", "")
    print("%s %10s  %-16s  %s" % (kind, size, mtime, label))


def print_container_line(info: dict, indent: str = "  ") -> None:
    title = info.get("title") or info.get("identifier") or info.get("path", "")
    kind = info.get("kind", "")
    print("%s[%s] %s" % (indent, kind, title))
    print("%s  路径：%s" % (indent, info.get("path", "")))
    identifier = info.get("identifier", "")
    if identifier:
        print("%s  标识：%s" % (indent, identifier))


def print_aliases(aliases) -> None:
    if not isinstance(aliases, dict) or not aliases:
        print("  （无）")
        return
    for key in sorted(aliases):
        print("  %s = %s" % (key, aliases[key]))


def print_ping(res: dict) -> None:
    index = res.get("index") or {}
    containers_built = "已构建" if index.get("containersBuilt") else "未构建"
    files_built = "已构建" if index.get("filesBuilt") else "未构建"
    print("%s %s — 调试服务可用" % (res.get("app", "WQFileBrowser"), res.get("version", "?")))
    print("端口：%s（仅本机回环）" % res.get("port", "?"))
    print("认证：%s" % ("通过" if res.get("authenticated") else "未通过"))
    print("索引：容器 %s 项（%s），文件 %s 项（%s）" % (
        index.get("containers", 0), containers_built,
        index.get("files", 0), files_built,
    ))


def print_index_result(res: dict) -> None:
    index = res.get("index") or res
    containers_built = "已构建" if index.get("containersBuilt") else "未构建"
    files_built = "已构建" if index.get("filesBuilt") else "未构建"
    print("容器索引：%s（%s 项）" % (containers_built, index.get("containers", 0)))
    print("文件索引：%s（%s 项）" % (files_built, index.get("files", 0)))
    if res.get("rebuild"):
        print("已重建索引。")


# ---------------------------------------------------------------------------
# HTTP client
# ---------------------------------------------------------------------------


class ApiClient:
    def __init__(self, host: str, port: int, token: str, timeout: float):
        self.host = host
        self.port = port
        self.token = token
        self.timeout = timeout
        # The API is always loopback/USB; never route it through a PC proxy.
        self._opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def _base_url(self) -> str:
        host = self.host
        if ":" in host and not host.startswith("["):
            host = "[%s]" % host
        return "http://%s:%d" % (host, self.port)

    def _http_error(self, exc: urllib.error.HTTPError) -> ApiError:
        payload = b""
        try:
            payload = exc.read()
        except Exception:  # noqa: BLE001 - best-effort error body
            payload = b""
        message = ""
        try:
            parsed = json.loads(payload.decode("utf-8", "replace"))
        except (ValueError, TypeError):
            parsed = None
        if isinstance(parsed, dict):
            value = parsed.get("error")
            if isinstance(value, str) and value.strip():
                message = value.strip()
        if not message:
            text = payload.decode("utf-8", "replace").strip()
            message = text[:500] if text else str(exc.reason or "请求失败")
        return ApiError(exc.code, message)

    def _connection_error_message(self, reason) -> str:
        port = self.port
        return "\n".join([
            "无法连接 %s:%d（%s）。" % (self.host, port, reason),
            "请检查：",
            "  1. iPad 已用 USB 连接并信任此电脑；WQFileBrowser 在前台，且“PC 调试接口”页的开关已打开；",
            "  2. 已转发端口：.\\.venv\\Scripts\\python.exe -m pymobiledevice3 usbmux forward %d %d" % (port, port),
            "  3. 或者给本命令加 --usb，让客户端在本地端口未打开时自动启动转发。",
        ])

    def _timeout_message(self) -> str:
        if self.timeout and self.timeout > 0:
            hint = "可用 --timeout 调大（0 表示不限）"
        else:
            hint = "当前 --timeout 0（不限）；若服务端无响应请检查 App 是否在前台"
        return "请求超时（%.0f 秒）：服务端可能正在构建索引或复制大量文件；%s。" % (self.timeout, hint)

    def _open(self, method: str, path: str, params=None, body=None, content_type=None):
        query = urllib.parse.urlencode(params or [])
        url = self._base_url() + path + (("?" + query) if query else "")
        request = urllib.request.Request(url, data=body, method=method)
        request.add_header("X-WQ-Token", self.token)
        request.add_header("User-Agent", "wqfs-client/1.0")
        request.add_header("Accept", "application/json")
        if body is not None:
            request.add_header("Content-Type", content_type or "application/octet-stream")
        timeout = self.timeout if self.timeout and self.timeout > 0 else None
        try:
            return self._opener.open(request, timeout=timeout)
        except urllib.error.HTTPError as exc:
            raise self._http_error(exc) from None
        except urllib.error.URLError as exc:
            if isinstance(exc.reason, (TimeoutError, socket.timeout)):
                raise ClientError(self._timeout_message()) from None
            raise ClientError(self._connection_error_message(exc.reason)) from None
        except (TimeoutError, socket.timeout):
            raise ClientError(self._timeout_message()) from None
        except (ConnectionError, OSError) as exc:
            raise ClientError(self._connection_error_message(exc)) from None

    def request_json(self, method: str, path: str, params=None, body=None,
                     content_type=None) -> dict:
        response = self._open(method, path, params=params, body=body, content_type=content_type)
        status = getattr(response, "status", 200)
        try:
            raw = response.read()
        except (http.client.HTTPException, ConnectionError, OSError, TimeoutError, socket.timeout) as exc:
            raise ClientError("读取服务端响应失败：%s" % exc) from None
        finally:
            response.close()
        try:
            parsed = json.loads(raw.decode("utf-8", "replace"))
        except ValueError:
            raise ApiError(status, "服务端返回了无法解析的响应（HTTP %d）" % status) from None
        if not isinstance(parsed, dict):
            raise ApiError(status, "服务端返回了意外的 JSON 类型")
        if parsed.get("ok") is not True:
            message = parsed.get("error")
            if not isinstance(message, str) or not message.strip():
                message = "请求失败"
            raise ApiError(status, message.strip())
        return parsed

    def download(self, path: str, params, out_path) -> int:
        """GET raw bytes to out_path, or to stdout when out_path is None."""
        response = self._open("GET", path, params=params)
        total = 0
        try:
            if out_path:
                target_dir = os.path.dirname(os.path.abspath(out_path)) or "."
                try:
                    fd, temp_path = tempfile.mkstemp(prefix=".wqfs-", dir=target_dir)
                except OSError as exc:
                    raise ClientError("无法在本地目录创建临时文件（%s）：%s" % (target_dir, exc)) from None
                try:
                    with os.fdopen(fd, "wb") as handle:
                        while True:
                            chunk = response.read(1024 * 1024)
                            if not chunk:
                                break
                            handle.write(chunk)
                            total += len(chunk)
                    os.replace(temp_path, out_path)
                except OSError as exc:
                    try:
                        os.unlink(temp_path)
                    except OSError:
                        pass
                    raise ClientError("写入本地文件 %s 失败：%s" % (out_path, exc)) from None
            else:
                stream = sys.stdout.buffer
                while True:
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    stream.write(chunk)
                    total += len(chunk)
                stream.flush()
        except (http.client.HTTPException, ConnectionError, TimeoutError, socket.timeout) as exc:
            raise ClientError("下载中断：%s" % exc) from None
        finally:
            response.close()
        return total


# ---------------------------------------------------------------------------
# USB port forwarding
# ---------------------------------------------------------------------------


def port_is_open(host: str, port: int, timeout: float = 0.4) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def stop_forward(proc) -> None:
    if proc is None or proc.poll() is not None:
        return
    if os.name == "nt":
        # A venv python.exe on Windows can be a launcher with the real
        # interpreter as a child; kill the whole tree so no forwarder lingers.
        try:
            subprocess.run(
                ["taskkill", "/PID", str(proc.pid), "/T", "/F"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
        except (OSError, subprocess.SubprocessError):
            pass
    try:
        proc.terminate()
    except OSError:
        pass
    try:
        proc.wait(timeout=3)
    except subprocess.TimeoutExpired:
        try:
            proc.kill()
        except OSError:
            pass
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass


def ensure_usb_forward(host: str, port: int, udid, wait_seconds: float = 25.0, verbose: bool = True):
    """Return a Popen for the forwarder, or None when nothing needed spawning."""
    if host not in LOOPBACK_HOSTS:
        raise ClientError("--usb 只能与 127.0.0.1/localhost/::1 一起使用（USB 转发只监听本机）。")
    if port_is_open(host, port):
        if verbose:
            print("[wqfs] 本地端口 %d 已开放，复用现有连接（不启动 USB 转发）。" % port, file=sys.stderr)
        return None

    command = [sys.executable, "-m", "pymobiledevice3", "usbmux", "forward", str(port), str(port)]
    if udid:
        command += ["--udid", udid]
    creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    try:
        proc = subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=creationflags,
        )
    except OSError as exc:
        raise ClientError(
            "无法启动 USB 转发进程（%s）。请确认当前 Python 环境已安装 pymobiledevice3。" % exc
        ) from None

    deadline = time.monotonic() + wait_seconds
    try:
        while time.monotonic() < deadline:
            code = proc.poll()
            if code is not None:
                raise ClientError(
                    "USB 端口转发进程已退出（退出码 %s），无法建立本地 %d 端口。\n"
                    "请确认 iPad 已通过 USB 连接并信任电脑、pymobiledevice3 可用、端口未被占用；\n"
                    "也可手动运行：.\\.venv\\Scripts\\python.exe -m pymobiledevice3 usbmux forward %d %d"
                    % (code, port, port, port)
                )
            if port_is_open(host, port):
                if verbose:
                    print("[wqfs] 已启动 USB 端口转发（本地 %d → 设备 %d，pid %s）。" % (port, port, proc.pid),
                          file=sys.stderr)
                return proc
            time.sleep(0.2)
    except BaseException:
        # Includes KeyboardInterrupt while waiting: never leave an orphan forwarder.
        stop_forward(proc)
        raise

    stop_forward(proc)
    raise ClientError(
        "等待 USB 端口转发超时（%.0f 秒）：本地 %d 端口仍未开放。\n"
        "请确认设备已连接并信任电脑；可手动运行 pymobiledevice3 usbmux forward 查看报错。"
        % (wait_seconds, port)
    )


# ---------------------------------------------------------------------------
# Command implementations
# ---------------------------------------------------------------------------


def read_write_payload(args) -> bytes:
    if args.content is not None:
        data = args.content.encode("utf-8")
    elif args.stdin:
        data = sys.stdin.buffer.read()
    else:
        try:
            with open(args.file, "rb") as handle:
                data = handle.read()
        except OSError as exc:
            raise ClientError("无法读取本地文件 %s：%s" % (args.file, exc)) from None
    if len(data) > MAX_BODY_BYTES:
        raise ClientError(
            "内容大小 %s 超过服务端 128 MiB 上限。" % format_size(len(data))
        )
    return data


def run_command(args, client: ApiClient) -> int:
    command = args.command
    json_mode = bool(args.json_output)

    if command == "ping":
        result = client.request_json("GET", "/api/ping")
        if json_mode:
            print_json(result)
        else:
            print_ping(result)
        return 0

    if command == "containers":
        result = client.request_json("GET", "/api/containers")
        if json_mode:
            print_json(result)
        else:
            containers = result.get("containers") or []
            print("容器（%d 个）：" % len(containers))
            for info in containers:
                print_container_line(info)
            if not containers:
                print("  （无）")
        return 0

    if command == "search":
        params = [
            ("q", args.query),
            ("scope", args.scope),
            ("content", "1" if args.content else "0"),
            ("limit", str(args.limit)),
        ]
        result = client.request_json("GET", "/api/search", params)
        if json_mode:
            print_json(result)
        else:
            print("搜索：%r（scope=%s，content=%s，limit=%s）" % (
                result.get("query", ""), result.get("scope", args.scope),
                "1" if result.get("content") else "0", result.get("limit", args.limit),
            ))
            scope = result.get("scope", "all")
            containers = result.get("containers") or []
            files = result.get("files") or []
            if scope in ("all", "containers"):
                print("容器（%d）：" % len(containers))
                if containers:
                    for info in containers:
                        print_container_line(info)
                else:
                    print("  （无）")
            if scope in ("all", "files"):
                print("文件（%d）：" % len(files))
                if files:
                    for entry in files:
                        print_entry_line(entry, include_path=True)
                else:
                    print("  （无）")
                limit = result.get("limit", args.limit)
                if limit and len(files) >= limit:
                    print("提示：文件结果达到 limit=%s，可能还有更多匹配；可用 --limit 0 获取全部。" % limit)
            if result.get("content"):
                print("提示：content=1 只扫描小文本文件（索引上限 1 MiB / 文件）。")
        return 0

    if command == "list":
        result = client.request_json("GET", "/api/list", [("path", args.path)])
        if json_mode:
            print_json(result)
        else:
            entries = result.get("entries") or []
            print("目录：%s（%d 项）" % (result.get("path", args.path), len(entries)))
            for entry in entries:
                print_entry_line(entry)
        return 0

    if command == "read":
        out_path = args.out
        if out_path == "-":
            out_path = None
        if out_path:
            total = client.download("/api/read", [("path", args.path)], out_path)
            summary = {"ok": True, "path": args.path, "out": out_path, "bytes": total}
            if json_mode:
                print_json(summary)
            else:
                print("已读取 %s → %s（%d 字节）" % (args.path, out_path, total))
        else:
            total = client.download("/api/read", [("path", args.path)], None)
            if json_mode:
                print(json.dumps({"ok": True, "path": args.path, "bytes": total, "stdout": True},
                                 ensure_ascii=False), file=sys.stderr)
            elif sys.stderr.isatty():
                print("已读取 %d 字节到 stdout。" % total, file=sys.stderr)
        return 0

    if command == "write":
        data = read_write_payload(args)
        result = client.request_json("POST", "/api/write", [("path", args.path)], body=data)
        if json_mode:
            print_json(result)
        else:
            print("已写入 %s（%s 字节）" % (result.get("path", args.path), result.get("bytes", len(data))))
        return 0

    if command == "mkdir":
        result = client.request_json("POST", "/api/mkdir", [("path", args.path)], body=b"")
        if json_mode:
            print_json(result)
        else:
            print("已创建目录 %s" % result.get("path", args.path))
        return 0

    if command == "delete":
        result = client.request_json("POST", "/api/delete", [("path", args.path)], body=b"")
        if json_mode:
            print_json(result)
        else:
            print("已删除 %s" % result.get("path", args.path))
        return 0

    if command == "rename":
        params = [("path", args.path), ("newName", args.new_name)]
        result = client.request_json("POST", "/api/rename", params, body=b"")
        if json_mode:
            print_json(result)
        else:
            print("已重命名：%s → %s" % (result.get("from", args.path), result.get("path", "")))
        return 0

    if command in ("copy", "move"):
        params = [("source", args.source), ("destination", args.destination)]
        endpoint = "/api/copy" if command == "copy" else "/api/move"
        result = client.request_json("POST", endpoint, params, body=b"")
        if json_mode:
            print_json(result)
        else:
            verb = "复制" if command == "copy" else "移动"
            print("已%s：%s → %s" % (
                verb, result.get("source", args.source), result.get("destination", args.destination),
            ))
        return 0

    if command == "aliases":
        if args.replace and not args.set:
            raise ClientError("--replace 只能与 --set 一起使用。")
        if args.set:
            updates = {}
            for item in args.set:
                if "=" not in item:
                    raise ClientError("--set 参数必须是 KEY=VALUE：%r" % (item,))
                key, value = item.split("=", 1)
                if not key:
                    raise ClientError("--set 的 KEY 不能为空。")
                updates[key] = value
            body = json.dumps({"aliases": updates, "replace": bool(args.replace)},
                              ensure_ascii=False).encode("utf-8")
            result = client.request_json("POST", "/api/aliases", body=body, content_type="application/json")
            if json_mode:
                print_json(result)
            else:
                print("已保存别名（共 %d 条；replace=%s）：" % (
                    result.get("count", len(result.get("aliases") or {})),
                    "true" if result.get("replace") else "false",
                ))
                print_aliases(result.get("aliases") or {})
        else:
            result = client.request_json("GET", "/api/aliases")
            if json_mode:
                print_json(result)
            else:
                print("别名（%d 条）：" % result.get("count", 0))
                print_aliases(result.get("aliases") or {})
        return 0

    if command == "logs":
        result = client.request_json("GET", "/api/logs", [("tail", str(args.tail))])
        if json_mode:
            print_json(result)
        else:
            print("日志文件：%s" % result.get("path", ""))
            lines = result.get("lines") or []
            if lines:
                print("\n".join(lines))
            else:
                print("（日志为空）")
        return 0

    if command == "files":
        params = [("limit", str(args.limit)), ("offset", str(args.offset))]
        result = client.request_json("GET", "/api/files", params)
        if json_mode:
            print_json(result)
        else:
            files = result.get("files") or []
            print("文件索引：共 %d 项；offset=%d，本页 %d 项（limit=%d；0=不限）" % (
                result.get("total", 0), result.get("offset", 0), len(files), result.get("limit", 0),
            ))
            for entry in files:
                print_entry_line(entry, include_path=True)
            if not files:
                print("（无）")
        return 0

    if command == "index":
        params = [("rebuild", "1")] if args.rebuild else []
        result = client.request_json("GET", "/api/index", params)
        if json_mode:
            print_json(result)
        else:
            print_index_result(result)
        return 0

    if command == "sync-names":
        return run_sync_names(args, client)

    raise ClientError("未知命令：%s" % command)


# ---------------------------------------------------------------------------
# sync-names: pymobiledevice3 apps list -> /api/aliases
# ---------------------------------------------------------------------------

ANSI_ESCAPE_RE = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1b\\))")


def _escape_invalid_json_backslashes(text: str) -> str:
    """Make every backslash a valid JSON escape.

    Some system apps carry names that are not valid UTF-8; after decoding with
    errors='replace' a raw backslash can end up before U+FFFD, e.g. ``\\\ufffd``.
    A literal backslash followed by a non-JSON escape character makes json.loads
    reject the whole 3 MB apps payload. Escape only the invalid cases, preserving
    valid ``\\n``, ``\\uXXXX``, ``\\\\`` and friends.
    """
    out = []
    i = 0
    n = len(text)
    valid_simple = set('"\\/bfnrt')
    hexdigits = set("0123456789abcdefABCDEF")
    while i < n:
        ch = text[i]
        if ch != "\\":
            out.append(ch)
            i += 1
            continue
        if i + 1 >= n:
            out.append("\\\\")
            i += 1
            continue
        nxt = text[i + 1]
        if nxt in valid_simple:
            out.append(ch)
            out.append(nxt)
            i += 2
            continue
        if nxt == "u" and i + 5 < n and all(c in hexdigits for c in text[i + 2:i + 6]):
            out.append(ch)
            out.append(nxt)
            i += 2
            continue
        out.append("\\\\")
        i += 1
    return "".join(out)


def sanitize_apps_output(text: str) -> str:
    """pymobiledevice3 emits colored output and a few non-JSON escapes such as
    \\xa9 (from NSHumanReadableCopyright), plus invalid UTF-8 in some system app
    names. Strip ANSI, turn \\xHH into \\u00HH, and escape invalid backslashes so
    json.loads can parse it."""
    text = ANSI_ESCAPE_RE.sub("", text)
    text = text.replace("\x1b", "")
    text = re.sub(r"\\x([0-9a-fA-F]{2})", r"\\u00\1", text)
    text = _escape_invalid_json_backslashes(text)
    return text


def parse_apps_payload(text: str):
    cleaned = sanitize_apps_output(text).lstrip("\ufeff \t\r\n")
    starts = [0]
    for marker in ("{", "["):
        position = cleaned.find(marker)
        if position >= 0:
            starts.append(position)
    decoder = json.JSONDecoder(strict=False)
    seen = set()
    last_error = None
    for start in sorted(starts):
        if start in seen:
            continue
        seen.add(start)
        candidate = cleaned[start:].lstrip()
        if not candidate:
            continue
        try:
            payload, _end = decoder.raw_decode(candidate)
        except ValueError as exc:
            last_error = exc
            continue
        if isinstance(payload, (dict, list)):
            return payload
    raise ValueError("apps list 输出不是可解析的 JSON（%s）" % (last_error or "无 JSON 起始符"))


def _first_text(*values):
    for value in values:
        if isinstance(value, str) and value.strip():
            return value.strip()
    return None


def _first_path(*values):
    for value in values:
        if isinstance(value, str) and value.startswith("/"):
            return value
    return None


def collect_app_records(payload) -> list:
    """Walk the apps list payload generically and return app name/container info."""
    records = []

    def walk(node, fallback_bundle=None):
        if isinstance(node, dict):
            bundle = node.get("CFBundleIdentifier")
            if not isinstance(bundle, str) or not bundle.strip():
                bundle = fallback_bundle if isinstance(fallback_bundle, str) and fallback_bundle.strip() else None
            has_id = isinstance(node.get("CFBundleIdentifier"), str)
            has_name = any(isinstance(node.get(key), str) for key in ("CFBundleDisplayName", "CFBundleName"))
            has_container = "Container" in node or "DataContainer" in node or "DataContainerPath" in node
            has_groups = isinstance(node.get("GroupContainers"), dict)
            if has_id or (has_name and (has_container or has_groups)):
                display = _first_text(node.get("CFBundleDisplayName"), node.get("CFBundleName"))
                # A few system apps carry non-UTF-8 names; decoding them would
                # leave U+FFFD and create bogus aliases. Fall back to built-in
                # names for those instead of recording a corrupted one.
                if isinstance(display, str) and "\ufffd" in display:
                    return
                container = _first_path(
                    node.get("Container"), node.get("DataContainer"), node.get("DataContainerPath"),
                )
                groups = node.get("GroupContainers")
                if not isinstance(groups, dict):
                    groups = {}
                records.append({
                    "bundle_id": bundle,
                    "display": display,
                    "container": container,
                    "groups": groups,
                })
                return
            for key, value in node.items():
                child_fallback = key if isinstance(key, str) and "." in key else fallback_bundle
                walk(value, child_fallback)
        elif isinstance(node, list):
            for value in node:
                walk(value, fallback_bundle)

    walk(payload)
    return records


def _is_apple_identifier(value: str) -> bool:
    return value.startswith("com.apple.") or value.startswith("group.com.apple.")


def build_aliases_from_records(records: list, include_apple: bool = False) -> dict:
    generated = {}

    def add(key, value):
        if not isinstance(key, str) or not key or not isinstance(value, str) or not value:
            return
        if not include_apple and _is_apple_identifier(key):
            return
        generated.setdefault(key, value)

    for record in records:
        bundle = record.get("bundle_id")
        display = record.get("display")
        name = _first_text(display, bundle)
        if not name:
            continue
        if not include_apple and isinstance(bundle, str) and bundle.startswith("com.apple."):
            continue
        if isinstance(bundle, str) and bundle:
            add(bundle, name)
        container = record.get("container")
        if isinstance(container, str) and container:
            add(container, name)
        groups = record.get("groups")
        if isinstance(groups, dict):
            for group_id, group_path in groups.items():
                if not isinstance(group_id, str) or not group_id:
                    continue
                if not include_apple and _is_apple_identifier(group_id):
                    continue
                add(group_id, name)
                if isinstance(group_path, str) and group_path:
                    add(group_path, name)
    return generated


def run_sync_names(args, client: ApiClient) -> int:
    command = [sys.executable, "-m", "pymobiledevice3", "apps", "list", "--type", args.app_type]
    if args.udid:
        command += ["--udid", args.udid]
    creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    # Force the child interpreter to write UTF-8. Without this, the Windows
    # console code page (e.g. GBK) makes Chinese/Japanese display names invalid
    # UTF-8 when captured through a pipe.
    child_env = os.environ.copy()
    child_env["PYTHONIOENCODING"] = "utf-8"
    child_env["PYTHONUTF8"] = "1"
    child_env["NO_COLOR"] = "1"
    try:
        proc = subprocess.run(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=180,
            creationflags=creationflags,
            env=child_env,
        )
    except OSError as exc:
        raise ClientError("无法运行 pymobiledevice3 apps list：%s" % exc) from None
    except subprocess.TimeoutExpired:
        raise ClientError("pymobiledevice3 apps list 超时（180 秒）。") from None

    text = proc.stdout.decode("utf-8", "replace")
    if proc.returncode != 0 and not text.strip():
        stderr = proc.stderr.decode("utf-8", "replace").strip()
        raise ClientError(
            "pymobiledevice3 apps list 失败（退出码 %s）：%s"
            % (proc.returncode, stderr[:500] if stderr else "无输出")
        )
    try:
        payload = parse_apps_payload(text)
    except ValueError as exc:
        stderr = proc.stderr.decode("utf-8", "replace").strip()
        detail = ("；stderr：%s" % stderr[:300]) if stderr else ""
        raise ClientError("无法解析 apps list 输出：%s%s" % (exc, detail)) from None

    records = collect_app_records(payload)
    generated = build_aliases_from_records(records, include_apple=bool(args.include_apple))

    existing_result = client.request_json("GET", "/api/aliases")
    existing = existing_result.get("aliases")
    if not isinstance(existing, dict):
        existing = {}

    additions = {}
    for key, value in generated.items():
        if not args.overwrite and key in existing:
            continue
        if existing.get(key) == value:
            continue
        additions[key] = value

    json_mode = bool(args.json_output)
    uploaded = False
    result = None
    if additions and not args.dry_run:
        body = json.dumps({"aliases": additions, "replace": False}, ensure_ascii=False).encode("utf-8")
        result = client.request_json("POST", "/api/aliases", body=body, content_type="application/json")
        uploaded = True

    summary = {
        "ok": True,
        "apps": len(records),
        "generated": len(generated),
        "existing": len(existing),
        "changed": len(additions),
        "uploaded": uploaded,
        "dryRun": bool(args.dry_run),
        "overwrite": bool(args.overwrite),
        "includeApple": bool(args.include_apple),
        "added": additions,
    }
    if uploaded and isinstance(result, dict):
        summary["total"] = result.get("count", len(result.get("aliases") or {}))
        summary["aliases"] = result.get("aliases") or {}
    else:
        merged = dict(existing)
        merged.update(additions)
        summary["total"] = len(merged)
        summary["aliases"] = merged

    if json_mode:
        print_json(summary)
        return 0

    print("解析到 %d 个 App，生成 %d 条候选别名（%s Apple 系统项）。" % (
        len(records), len(generated),
        "包含" if args.include_apple else "跳过",
    ))
    print("已有别名 %d 条；%s模式下将新增/更新 %d 条。" % (
        len(existing), "覆盖" if args.overwrite else "仅补充缺失", len(additions),
    ))
    if additions:
        shown = sorted(additions.items())[:40]
        for key, value in shown:
            print("  %s = %s" % (key, value))
        if len(additions) > len(shown):
            print("  ... 其余 %d 条" % (len(additions) - len(shown)))
    if args.dry_run:
        print("（--dry-run：未上传。）")
    elif not additions:
        print("没有需要新增/更新的别名（已有别名保持不变；需要覆盖可加 --overwrite）。")
    else:
        print("已上传；当前别名总数：%s。" % (result.get("count", "?") if isinstance(result, dict) else "?"))
    return 0


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------


def report_error(message: str, json_mode: bool) -> int:
    if json_mode:
        print(json.dumps({"ok": False, "error": message}, ensure_ascii=False), file=sys.stderr)
    else:
        print("错误：%s" % message, file=sys.stderr)
    return 1


def main(argv=None) -> int:
    configure_stdio()
    parser = build_parser()
    args = parser.parse_args(argv)
    json_mode = bool(getattr(args, "json_output", False))
    try:
        token = (args.token or os.environ.get(TOKEN_ENV) or "").strip()
        if not token:
            raise ClientError(
                "未提供 Token：请使用 --token <token>，或设置环境变量 %s。"
                "Token 可在 App 的“PC 调试接口”页复制。" % TOKEN_ENV
            )
        if args.udid and not args.usb:
            raise ClientError("--udid 只能与 --usb 一起使用。")
        client = ApiClient(args.host, args.port, token, args.timeout)
        forwarder = None
        if args.usb:
            forwarder = ensure_usb_forward(args.host, args.port, args.udid,
                                           wait_seconds=25.0, verbose=not json_mode)
        try:
            return run_command(args, client)
        finally:
            stop_forward(forwarder)
    except ApiError as exc:
        message = "[HTTP %d] %s" % (exc.status, exc.message)
        if exc.status == 401:
            message += "\n提示：Token 无效或已重置；请在 App 的“PC 调试接口”页重新复制 Token（或更新 WQFS_TOKEN）。"
        elif exc.status == 404 and exc.message.strip().lower() == "not found":
            message += "\n提示：服务端没有该路由；请确认 App 版本与客户端匹配。"
        return report_error(message, json_mode)
    except ClientError as exc:
        return report_error(str(exc), json_mode)
    except KeyboardInterrupt:
        if not json_mode:
            print("\n已中断。", file=sys.stderr)
        return 130
    except BrokenPipeError:
        try:
            sys.stdout.close()
        except OSError:
            pass
        return 0


if __name__ == "__main__":
    sys.exit(main())
