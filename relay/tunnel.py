import argparse
import base64
import ipaddress
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading

# The relay forwards TCP, not HTTP: the phone negotiates TLS directly with Host.
def folder():
    return Path(os.environ.get("NOVA_DATA", str(Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "NovaAI")))

def config_path():
    return folder() / "relay.json"

def identity_path():
    return folder() / "relay_ed25519"

def load_settings():
    p = config_path()
    if not p.exists():
        return None
    d = json.loads(p.read_text(encoding="utf-8"))
    ipaddress.IPv4Address(d["server"])
    port = int(d["port"])
    if not 1024 <= port <= 65535:
        raise ValueError("Invalid relay port")
    return {"server": d["server"], "port": port}

def ssh_args(settings, local_host, local_port):
    address = str(ipaddress.IPv4Address(local_host))
    if address == "0.0.0.0":
        address = "127.0.0.1"
    return [
        shutil.which("ssh") or "ssh", "-N", "-T",
        "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
        "-o", "IdentitiesOnly=yes", "-o", "ExitOnForwardFailure=yes",
        "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
        "-o", "ConnectTimeout=8", "-o", "LogLevel=DEBUG1", "-i", str(identity_path()),
        "-R", f"0.0.0.0:{settings['port']}:{address}:{int(local_port)}",
        "nova-relay@" + settings["server"],
    ]

class Tunnel:
    def __init__(self, settings, local_host, local_port, output=print):
        self.command = ssh_args(settings, local_host, local_port)
        self.output = output
        self.stop_event = threading.Event()
        self.process = None
        self.thread = threading.Thread(target=self.worker, daemon=True)

    def start(self):
        self.thread.start()

    def worker(self):
        while not self.stop_event.is_set():
            try:
                self.output("[Relay] Connecting to VPS...")
                self.process = subprocess.Popen(self.command, stdin=subprocess.DEVNULL,
                                                stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                                                text=True, encoding="utf-8", errors="replace")
                if self.stop_event.is_set():
                    self.process.terminate()
                for line in self.process.stderr:
                    if "remote forward success" in line.lower():
                        self.output("[Relay] Remote forwarding active")
                    elif not line.startswith("debug"):
                        self.output("[Relay] " + line.rstrip())
                self.process.wait()
            except OSError as exc:
                self.output("[Relay] " + str(exc))
            finally:
                self.process = None
            if not self.stop_event.is_set():
                self.output("[Relay] Reconnecting in 5 seconds")
                self.stop_event.wait(5)

    def stop(self):
        self.stop_event.set()
        if self.process is not None and self.process.poll() is None:
            self.process.terminate()

def remote_script(public_key, port):
    if not isinstance(public_key,str) or not public_key or not 1024 <= int(port) <= 65535:
        raise ValueError("Invalid relay key or port")
    base64.b64decode(public_key,validate=True)
    port=int(port)
    # Only the public key leaves this computer; root password is entered into SSH itself.
    remote = r'''set -eu
[ "$(id -u)" = 0 ]
port=PORT
config=/etc/ssh/sshd_config.d/91-nova-relay.conf
if getent passwd nova-relay >/dev/null && [ ! -f "$config" ]; then
  echo "Existing nova-relay account is not managed by Nova AI"; exit 1
fi
if [ ! -d /etc/ssh/sshd_config.d ]; then
  echo "Unsupported OpenSSH configuration layout"; exit 1
fi
if ! getent passwd nova-relay >/dev/null; then
  useradd --system --create-home --shell /bin/false nova-relay
fi
home="$(getent passwd nova-relay | cut -d: -f6)"
install -d -m 700 -o nova-relay -g "$(id -gn nova-relay)" "$home/.ssh"
if [ -s "$home/.ssh/authorized_keys" ] && ! grep -Fxq 'KEYLINE' "$home/.ssh/authorized_keys"; then
  echo "A different relay key already exists; refusing to replace it"; exit 1
fi
printf '%s\n' 'KEYLINE' > "$home/.ssh/authorized_keys"
chown nova-relay:"$(id -gn nova-relay)" "$home/.ssh/authorized_keys"
chmod 600 "$home/.ssh/authorized_keys"
tmp=$(mktemp)
cat > "$tmp" <<'EOF'
Match User nova-relay
    AuthenticationMethods publickey
    PasswordAuthentication no
    AllowTcpForwarding remote
    GatewayPorts clientspecified
    PermitListen 0.0.0.0:PORT
    PermitTTY no
    AllowAgentForwarding no
    X11Forwarding no
    PermitTunnel no
    ForceCommand /bin/false
Match all
EOF
if [ -f "$config" ] && ! cmp -s "$tmp" "$config"; then
  echo "Existing relay configuration differs; refusing to replace it"; rm "$tmp"; exit 1
fi
already=0
[ ! -f "$config" ] || already=1
install -m 644 "$tmp" "$config"
rm "$tmp"
if ! /usr/sbin/sshd -t || ! /usr/sbin/sshd -T -C user=nova-relay,host=localhost,addr=127.0.0.1 | grep -q '^gatewayports clientspecified$'; then
  [ "$already" = 1 ] || rm "$config"
  echo "OpenSSH rejected configuration"; exit 1
fi
if ! (systemctl reload sshd 2>/dev/null || systemctl reload ssh); then
  [ "$already" = 1 ] || rm "$config"
  echo "Could not reload sshd"; exit 1
fi
if command -v ufw >/dev/null && LC_ALL=C ufw status | grep -q '^Status: active'; then
  ufw allow PORT/tcp comment 'Nova AI Relay'
fi
echo "Relay SSH account configured on TCP PORT."
'''
    line = f'restrict,port-forwarding,permitlisten="0.0.0.0:{port}" ssh-ed25519 {public_key} nova-ai-relay'
    return remote.replace("PORT", str(port)).replace("KEYLINE", line)


def setup(server, port):
    ipaddress.IPv4Address(server)
    if not 1024 <= port <= 65535:
        raise ValueError("Port must be 1024-65535")
    folder().mkdir(parents=True, exist_ok=True)
    key = identity_path()
    if not key.exists():
        subprocess.run(["ssh-keygen", "-t", "ed25519", "-N", "", "-f", str(key)], check=True)
    pub = key.with_suffix(".pub").read_text(encoding="ascii").strip().split()
    if len(pub) < 2 or pub[0] != "ssh-ed25519":
        raise ValueError("Invalid relay public key")
    base64.b64decode(pub[1], validate=True)
    remote = remote_script(pub[1], port)
    encoded = base64.b64encode(remote.encode("utf-8")).decode("ascii")
    print("Verify the VPS SSH host fingerprint against the provider console before accepting it.")
    subprocess.run(["ssh", "-o", "ConnectTimeout=10", "-o", "StrictHostKeyChecking=ask",
                    "root@" + server, "printf %s " + encoded + " | base64 -d | sh"], check=True)
    settings = {"server": server, "port": port}
    config_path().write_text(json.dumps(settings), encoding="utf-8")
    print(f"Remote URL: https://{server}:{port}")
    print("Restart Nova AI Host; it will start the reverse tunnel automatically.")

def main():
    parser = argparse.ArgumentParser(description="Provision the Nova AI SSH relay")
    parser.add_argument("server")
    parser.add_argument("--port", type=int, default=47901)
    args = parser.parse_args()
    setup(args.server, args.port)

if __name__ == "__main__":
    main()
