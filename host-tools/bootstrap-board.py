#!/usr/bin/env python3
"""First contact with a freshly flashed PYNQ board (default login xilinx/xilinx):
installs the host's SSH public key and passwordless sudo for user xilinx.
usage: bootstrap-board.py <board-ip> [pubkey-file]   (needs python3-pexpect on the host)
The default PYNQ password is the published image default, not a secret; it is only used here."""
import os, sys, pexpect
host = sys.argv[1]
pub = open(os.path.expanduser(sys.argv[2] if len(sys.argv) > 2 else '~/.ssh/id_rsa.pub')).read().strip()
user = pw = 'xilinx'
remote = (f"mkdir -p ~/.ssh && chmod 700 ~/.ssh && "
          f"(grep -qF '{pub.split()[1]}' ~/.ssh/authorized_keys 2>/dev/null || echo '{pub}' >> ~/.ssh/authorized_keys) && "
          f"chmod 600 ~/.ssh/authorized_keys && "
          f"echo {pw} | sudo -S -p '' sh -c 'echo \"xilinx ALL=(ALL) NOPASSWD: ALL\" > /etc/sudoers.d/90-xilinx-nopasswd && "
          f"chmod 440 /etc/sudoers.d/90-xilinx-nopasswd && visudo -cq' && echo BOOTSTRAP_OK")
child = pexpect.spawn('ssh', ['-o', 'StrictHostKeyChecking=accept-new', '-o', 'PreferredAuthentications=password',
                              '-o', 'PubkeyAuthentication=no', '-o', 'ForwardAgent=no', '-o', 'ForwardX11=no',
                              f'{user}@{host}', remote], encoding='utf-8', timeout=60)
if child.expect(['assword:', pexpect.EOF, pexpect.TIMEOUT]) != 0:
    sys.exit(f"no password prompt from {host}: {child.before}")
child.sendline(pw); child.expect(pexpect.EOF)
out = child.before.replace(pw, '[REDACTED]')
print(out.strip())
sys.exit(0 if 'BOOTSTRAP_OK' in out else 1)
