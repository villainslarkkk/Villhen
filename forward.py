#!/usr/bin/env python3
"""Start Akatsuki and expose it with a free Cloudflare Quick Tunnel."""
import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import importlib.util
from pathlib import Path
import queue
import re
import shutil
import subprocess
import sys
import threading
import time

from tools.payload import inspect_image


ROOT = Path(__file__).resolve().parent
HOST = ROOT / 'ps4-akatsuki-jailbreak-main'
LOADED_MESSAGE = 'DeadHEN V1.0.0 loaded, Coded by ItsSploited-IDntUseModz'
PUBLIC_URL = re.compile(r'https://[a-z0-9-]+\.trycloudflare\.com\b', re.I)


def load_host():
    spec = importlib.util.spec_from_file_location('akatsuki_forward_server', HOST / 'server.py')
    host = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(host)
    return host


def stop_process(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)


def run_tunnel(process, output, startup_timeout):
    lines = queue.Queue()

    def read_logs():
        try:
            for line in process.stdout:
                lines.put(line.rstrip())
        finally:
            lines.put(None)

    reader = threading.Thread(target=read_logs, daemon=True)
    reader.start()
    deadline = time.monotonic() + startup_timeout
    origin = None
    connected = False
    announced = False
    try:
        while True:
            if not announced and time.monotonic() >= deadline:
                raise RuntimeError('Tunnel connection timed out. Check the cloudflared messages above.')
            try:
                line = lines.get(timeout=1)
            except queue.Empty:
                continue
            if line is None:
                result = process.wait(timeout=5)
                if not announced:
                    raise RuntimeError('cloudflared exited before the public tunnel connected.')
                print('\nTunnel stopped; its public URL is no longer available.', flush=True)
                return result
            print(line, flush=True)
            match = PUBLIC_URL.search(line)
            if match:
                origin = match.group(0)
            if 'Registered tunnel connection' in line:
                connected = True
            if origin and connected and not announced:
                ps4_url = origin + '/'
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_text(LOADED_MESSAGE + '\nPS4 URL: ' + ps4_url +
                                  '\nLive log: ' + origin + '/live' +
                                  '\nKeep forward.py running; this URL is temporary.\n',
                                  encoding='utf-8')
                announced = True
                print('\nPS4 browser -> ' + ps4_url, flush=True)
                print('Live log    -> ' + origin + '/live', flush=True)
                print('Log files   -> ' + origin + '/logs', flush=True)
                print('Link saved  -> ' + str(output), flush=True)
                print('Keep this terminal open. Ctrl-C stops the host and tunnel.\n', flush=True)
    finally:
        stop_process(process)
        reader.join(timeout=2)
        if process.stdout:
            process.stdout.close()
        if announced:
            output.unlink(missing_ok=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=0,
                        help='Internal HTTP port; 0 selects an available port (default).')
    parser.add_argument('--cloudflared', help='Path to the cloudflared executable.')
    parser.add_argument('--startup-timeout', type=float, default=90,
                        help='Maximum seconds to wait for a public tunnel connection.')
    parser.add_argument('--output', type=Path, default=ROOT / 'public-url.txt',
                        help='Save the PS4 URL here while the tunnel is running.')
    args = parser.parse_args(argv)
    if not 0 <= args.port <= 65535 or args.startup_timeout <= 0:
        parser.error('Port must be 0–65535 and startup timeout must be positive.')

    executable = shutil.which(args.cloudflared or 'cloudflared')
    if not executable:
        print('cloudflared is required. Install Cloudflare’s free tunnel client:', file=sys.stderr)
        print('https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/',
              file=sys.stderr)
        print('Windows: winget install --id Cloudflare.cloudflared -e', file=sys.stderr)
        return 1

    server = None
    server_thread = None
    process = None
    try:
        info = inspect_image((HOST / 'deadhen.bin').read_bytes())
        host = load_host()
        server = ThreadingHTTPServer(('127.0.0.1', args.port),
                                    partial(host.Handler, directory=str(HOST)))
        server_thread = threading.Thread(target=server.serve_forever, daemon=True)
        server_thread.start()
        port = server.server_address[1]
        print(LOADED_MESSAGE, flush=True)
        print('Serving the rebuilt DeadHEN payload for PS4 ' + info['firmware'] + '.', flush=True)
        print('Starting a free Cloudflare Quick Tunnel; no account or router forwarding needed.', flush=True)
        process = subprocess.Popen(
            [executable, 'tunnel', '--no-autoupdate', '--protocol', 'http2',
             '--url', 'http://127.0.0.1:' + str(port)],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        return run_tunnel(process, args.output, args.startup_timeout)
    except KeyboardInterrupt:
        print('\nStopping the host and tunnel.', flush=True)
        return 0
    except PermissionError as error:
        print('This session denied a required operation: ' + str(error), file=sys.stderr)
        print('Run python3 forward.py in your PC terminal outside the restricted session.', file=sys.stderr)
        return 1
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print('Forwarding failed: ' + str(error), file=sys.stderr)
        return 1
    finally:
        if process:
            stop_process(process)
        if server:
            if server_thread and server_thread.is_alive():
                server.shutdown()
                server_thread.join(timeout=2)
            server.server_close()


if __name__ == '__main__':
    sys.exit(main())
