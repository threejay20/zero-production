# Runbook: build a Zero_Production lab node

**Status: RECONSTRUCTED. Config sections verified against the live nodes 2026-09-04; the
procedure has still never been run start to finish on a blank machine.**
This was written after `zp-cp-1` was built by hand. Every step below is what was actually run,
but the sequence has never been executed start to finish on a blank machine. Until it has, treat
it as a record rather than a procedure. Phase 3 replaces it with Vagrant and Ansible.

## Scope

Builds one Ubuntu 24.04 LTS node suitable for K3s, on VirtualBox, on a Windows 11 Home host.
Produces a node that is hardened, key-only over SSH, firewalled, time-synced, and patching
itself.

## Host prerequisites

VirtualBox 7.2 or later, and the Windows hypervisor **off** so VirtualBox gets raw VT-x:

```powershell
Get-ComputerInfo -Property HyperVisorPresent          # must be False
Get-CimInstance Win32_Processor |
  Select-Object VirtualizationFirmwareEnabled, SecondLevelAddressTranslationExtensions
```

Both CPU flags must be `True`. If `HyperVisorPresent` is `True`, VirtualBox falls back to NEM
("snail execution mode") and guests hang. See ADR-0008.

Disable host sleep while VMs run. A suspended host wrecks a guest's virtual clock and wedges it:

```powershell
powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-dc 0
```

## 1. Host-only network (once per host)

```powershell
$vbox = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
& $vbox hostonlyif create
& $vbox list hostonlyifs | Select-String "^(Name|IPAddress|NetworkMask):"

$hoif = 'VirtualBox Host-Only Ethernet Adapter'
& $vbox hostonlyif ipconfig $hoif --ip 192.168.56.1 --netmask 255.255.255.0
& $vbox dhcpserver modify --ifname $hoif --disable
```

DHCP is disabled deliberately. Nodes get static addresses; a control plane whose IP can change
on reboot is a control plane whose certificates stop matching.

## 2. Create the VM

Substitute the node name and memory. `zp-cp-1` is 2048 MB, `zp-w-1` is 1536 MB.

```powershell
$vbox  = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
$vmdir = 'C:\Users\3Jay\VirtualBox VMs'
$iso   = 'C:\Users\3Jay\ISOs\ubuntu-24.04.4-live-server-amd64.iso'
$name  = 'zp-cp-1'
$hoif  = 'VirtualBox Host-Only Ethernet Adapter'

& $vbox createvm --name $name --ostype "Ubuntu24_LTS_64" --basefolder $vmdir --register

& $vbox modifyvm $name `
    --memory 2048 --cpus 2 --vram 16 `
    --boot1 dvd --boot2 disk --boot3 none --boot4 none `
    --audio-driver none --usb off `
    --ioapic on --rtcuseutc on `
    --paravirtprovider kvm --nested-hw-virt off

& $vbox createmedium disk --filename "$vmdir\$name\$name.vdi" --size 20480 --format VDI --variant Standard

& $vbox storagectl $name --name "SATA" --add sata --controller IntelAhci --portcount 2 --bootable on
& $vbox storageattach $name --storagectl "SATA" --port 0 --device 0 --type hdd      --medium "$vmdir\$name\$name.vdi"
& $vbox storageattach $name --storagectl "SATA" --port 1 --device 0 --type dvddrive --medium $iso

& $vbox modifyvm $name --nic1 nat      --nictype1 virtio
& $vbox modifyvm $name --nic2 hostonly --nictype2 virtio --hostonlyadapter2 $hoif
```

Why these flags:

| Flag | Reason |
| --- | --- |
| `--rtcuseutc on` | Hardware clock in UTC. Every server and every cloud instance runs UTC. Local-time clocks break log correlation and produce DST bugs twice a year |
| `--ioapic on` | Required for more than one vCPU. Without it the guest sees one core |
| `--paravirtprovider kvm` | Linux guest uses KVM paravirtualisation hints instead of emulating timers slowly |
| `--nested-hw-virt off` | Not available under this host configuration; asking for it fails confusingly |
| `--variant Standard` | Thin provisioning. `Fixed` writes 20 GB of zeroes immediately |
| `--nictype virtio` | Paravirtualised NIC. Faster and lower CPU than the emulated Intel PRO/1000 default |
| `--audio-driver none`, `--usb off` | A device you do not emulate is a device that cannot fail |

**Two networks, two jobs.** NIC1 (NAT) is outbound internet only; every node gets the identical
`10.0.2.15` and they cannot see each other on it. NIC2 (host-only) carries all node-to-node and
workstation-to-node traffic, on stable addresses that do not change when the laptop moves
between WiFi networks. See ADR-0007.

## 3. Install Ubuntu

Boot the ISO, choose **Try or Install Ubuntu Server** (the GA kernel, not HWE — there is no new
hardware to enable in a VM, and a kernel that rolls forward twice a year under a cluster is a
source of surprises).

| Screen | Choice |
| --- | --- |
| Installer update | Continue without updating. Deterministic beats latest |
| Type of install | **Ubuntu Server (minimized)** |
| Network `enp0s3` | Leave as DHCP |
| Network `enp0s8` | Manual: subnet `192.168.56.0/24`, address `192.168.56.11/24`, **gateway blank**, nameservers blank |
| Proxy / mirror | blank / default |
| Storage | Entire disk, **LVM on**, no encryption |
| Profile | server name matches the node name; user `justin` |
| SSH | **Install OpenSSH server: yes** |
| Featured snaps | select none |

**The blank gateway on `enp0s8` is the step most likely to be got wrong.** A host gets exactly
one default route. Two produces asymmetric routing, and the symptom is intermittent DNS failures
rather than an error.

After install, detach the ISO and boot from disk:

```powershell
& $vbox storageattach $name --storagectl "SATA" --port 1 --device 0 --type dvddrive --medium emptydrive
& $vbox modifyvm $name --boot1 disk --boot2 none
```

## 4. Networking, made durable

The installer's `enp0s8` config does not always persist. Write our own, and stop cloud-init
regenerating over it:

```bash
sudo tee /etc/netplan/99-zp-lab.yaml >/dev/null <<'EOF'
network:
  version: 2
  ethernets:
    enp0s8:
      dhcp4: false
      dhcp6: false
      addresses:
        - 192.168.56.11/24
EOF

sudo chmod 600 /etc/netplan/99-zp-lab.yaml
echo 'network: {config: disabled}' | sudo tee /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
sudo netplan generate
sudo netplan apply
```

`netplan generate` validates without touching the running network; `apply` activates. When doing
this over SSH on a remote machine, use `sudo netplan try` instead — it rolls back automatically
after 120 seconds unless confirmed.

Verify:

```bash
ip -brief addr
ip route
```

Exactly one `default via` line, and it must be on `enp0s3`.

### Name resolution between nodes

There is no DNS server on the lab network. CoreDNS answers for Kubernetes objects only and knows
nothing about the nodes as machines, so without this step a node can reach its peer by address
and not by name.

```bash
grep -q '# zp-lab hosts' /etc/hosts || sudo tee -a /etc/hosts >/dev/null <<'EOF'

# zp-lab hosts
192.168.56.11 zp-cp-1
192.168.56.12 zp-w-1
EOF

getent hosts zp-cp-1 zp-w-1
```

The `grep -q ... ||` guard makes this safe to run repeatedly. Without it, re-running the step
appends a second copy, and duplicated `/etc/hosts` entries are a genuinely unpleasant thing to
debug later. The `# zp-lab hosts` marker is what the guard matches on, and it also tells a future
reader those lines were added deliberately rather than by an installer.

`/etc/hosts` is **first match wins**, so the installer's existing `127.0.1.1 <hostname>` line
still answers for the node's own name. That is intended: what this step fixes is each node's
ability to resolve the *other* node. Note that this precedence is the opposite of netplan's
last-wins merge in the step above, and the same as `sshd_config` in step 8. The rule is per-tool
convention with no unifying logic, and assuming the wrong one is a common cause of "I changed the
config and nothing happened".

`getent hosts` is the verification rather than `ping`, both because it queries the system's real
resolution path in the order any program would, and because `ping` is not present on a minimized
install.

At two or three nodes a static file is the right answer: no moving parts, cannot be down. At
thirty it becomes a maintenance burden and wants real DNS. On AWS the question does not arise,
because VPC DNS resolves EC2 private names automatically.

## 5. Reclaim the disk

Ubuntu's installer allocates only part of the volume group to the root volume.

```bash
sudo pvs ; sudo vgs ; sudo lvs ; df -h /
sudo lvextend -l +100%FREE -r /dev/ubuntu-vg/ubuntu-lv
df -h /
```

`-r` resizes the filesystem too. Growing the block device alone changes nothing that `df` can
see — the filesystem has to be told separately. The same two-layer surprise waits on AWS when
you grow an EBS volume and `df` does not change.

## 6. Remove swap

```bash
swapon --show
sudo swapoff -a
sudo sed -i.bak '/\bswap\b/s/^/#/' /etc/fstab
sudo rm -f /swap.img
free -h
```

Kubernetes assumes memory limits are hard boundaries. With swap on, a pod reported as using
500Mi might have gigabytes paged to disk, invisible in metrics, running at a fraction of speed.
Kubernetes prefers predictable death (`OOMKilled`) to unpredictable degradation.

## 7. Basic tooling

The minimized image has no `ping`. Add only what is needed:

```bash
sudo apt-get update
sudo apt-get install -y iputils-ping
```

## 8. SSH keys and hardening

On the **workstation**, once per lab (not per node):

```powershell
ssh-keygen -t ed25519 -C "justin@zp-lab" -f "$env:USERPROFILE\.ssh\zp_lab_ed25519"
```

Use a passphrase. Install the public key on the node:

```powershell
Get-Content "$env:USERPROFILE\.ssh\zp_lab_ed25519.pub" |
  ssh justin@192.168.56.11 "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
```

**PowerShell pipes CRLF.** Strip it on the node or the key line ends with a stray `^M`:

```bash
sed -i 's/\r$//' ~/.ssh/authorized_keys
cat -A ~/.ssh/authorized_keys      # must end with $ and no ^M
```

Verify key auth works **before** disabling passwords, and keep a session open throughout.

```bash
sudo tee /etc/ssh/sshd_config.d/01-zp-hardening.conf >/dev/null <<'EOF'
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AuthenticationMethods publickey
AllowUsers justin
X11Forwarding no
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
EOF

sudo chmod 644 /etc/ssh/sshd_config.d/01-zp-hardening.conf
sudo sshd -t
sudo sshd -T | grep -Ei '^(passwordauthentication|permitrootlogin|allowusers)'
sudo systemctl reload ssh.service
```

**The `01-` prefix is not cosmetic.** `sshd_config` takes the FIRST value it obtains for each
keyword, and Ubuntu ships `50-cloud-init.conf` containing `PasswordAuthentication yes`. A file
named `99-` would be read and silently ignored.

`sshd -T` reads the files on disk. It does not report what the running daemon is doing — Ubuntu's
`ssh.socket` hands off to a long-lived `ssh.service` that read its config at startup, so a reload
is required.

Then attempt to bypass it, from a new window:

```powershell
ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password justin@192.168.56.11
```

Must be refused with `Permission denied (publickey)`. A control you have not tried to bypass is
a control you have assumed.

## 9. Firewall

```bash
which ufw || sudo apt-get install -y ufw

sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from 192.168.56.0/24 to any port 22 proto tcp comment 'SSH from lab net'
sudo ufw show added          # confirm the SSH rule EXISTS before enabling
sudo ufw enable
sudo ufw status verbose
```

Kubernetes ports are added separately in `k3s-install.md`.

Then the change that matters for containers:

```bash
sudo sed -i.bak 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="ACCEPT"/' /etc/default/ufw
sudo ufw reload
sudo ufw status verbose      # third value must read "allow (routed)"
```

ufw defaults the FORWARD chain to DROP. Pod-to-pod traffic between nodes is *forwarded* through
the host, not delivered to it, so every cross-node packet would vanish with no error.

## 10. Time

```bash
sudo apt-get install -y chrony
sudo systemctl enable --now chrony
chronyc tracking
timedatectl status
```

Chrony rather than the default `systemd-timesyncd` because it **steps** the clock on a large
offset instead of slewing back over hours. On a VM whose host sleeps, that matters. etcd leases
and TLS validity windows assume clocks agree within seconds.

## 11. Unattended security updates

```bash
sudo tee /etc/apt/apt.conf.d/20auto-upgrades >/dev/null <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Download-Upgradeable-Packages "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

sudo tee /etc/apt/apt.conf.d/99-zp-unattended.conf >/dev/null <<'EOF'
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Automatic-Reboot-WithUsers "false";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-New-Unused-Dependencies "true";
Unattended-Upgrade::MinimalSteps "true";
EOF

sudo apt-config dump | grep -i '^Unattended-Upgrade::\(Automatic-Reboot\|Remove\|MinimalSteps\)'
sudo unattended-upgrade --dry-run --debug 2>&1 | tail -20
```

Security updates only, **no automatic reboot**. Kernel reboots stay deliberate.
`Remove-Unused-Kernel-Packages` prevents `/boot` filling — a 1.8 GB partition holds only so many
kernels, and a full `/boot` breaks `apt` mid-transaction.

Note the merge direction differs again: `apt.conf.d` is **last wins**, the opposite of
`sshd_config`. Three config systems on one machine, three sets of rules. Always check.

## 12. Snapshot

Shut down cleanly and confirm nothing is running before snapshotting.

```powershell
& $vbox controlvm $name acpipowerbutton
Start-Sleep -Seconds 45
& $vbox list runningvms                 # MUST be empty

& $vbox snapshot $name take "base-hardened" --description "..."
Get-ChildItem "$vmdir\$name\Snapshots" -Filter *.sav    # MUST return nothing
```

A snapshot of a running VM captures its memory too, and the clone comes back **suspended** with a
stale clock. `VBoxManage discardstate` fixes it after the fact; not doing it in the first place
is better. A `.sav` file in the Snapshots folder is the evidence.

## Cloning a node

`clonevm` from the snapshot, then break the three identities that cloning duplicates:

```powershell
& $vbox clonevm "zp-cp-1" --snapshot "base-hardened" --mode machine --name "zp-w-1" --basefolder $vmdir --register
& $vbox discardstate "zp-w-1"           # only if the source snapshot held a saved state
& $vbox modifyvm "zp-w-1" --memory 1536 --cpus 2
& $vbox showvminfo "zp-w-1" --machinereadable | Select-String '^macaddress[12]='
```

MACs regenerate automatically. Confirm they differ from the source anyway.

Start the clone **with the source powered off**, because both believe they are `192.168.56.11`.
Then, on the clone:

```bash
sudo hostnamectl set-hostname zp-w-1
sudo sed -i.bak 's/zp-cp-1/zp-w-1/g' /etc/hosts

sudo rm -f /etc/machine-id
sudo systemd-machine-id-setup
sudo rm -f /var/lib/dbus/machine-id
sudo ln -s /etc/machine-id /var/lib/dbus/machine-id

sudo rm -f /etc/ssh/ssh_host_*
sudo ssh-keygen -A

sudo sed -i.bak 's|192.168.56.11/24|192.168.56.12/24|' /etc/netplan/99-zp-lab.yaml
sudo rm -f /etc/netplan/*.bak
sudo netplan generate
sudo reboot
```

Why each one:

* **hostname** — kubelet takes the node name from it. Two nodes claiming one name is not a
  cluster, it is a fight.
* **`/etc/machine-id`** — systemd's permanent identity for the machine. journald stamps every log
  line with it and systemd-networkd derives its DHCP client identifier from it.
* **SSH host keys** — until they are regenerated, the clone can impersonate the original to any
  client that has ever trusted it, and host key verification cannot tell. Every cloud image build
  deletes host keys as its final step for exactly this reason.

Verify both nodes differ on all four:

```powershell
ssh zp-cp-1 "hostname; cat /etc/machine-id; ip -brief addr show enp0s8; ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
ssh zp-w-1  "hostname; cat /etc/machine-id; ip -brief addr show enp0s8; ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
```

## Known traps

| Symptom | Cause |
| --- | --- |
| Guest hangs at "Loading essential drivers", no error | Host slept with the VM running. `VBox.log` shows a huge `offVirtualSync`. Full poweroff, do not reset |
| `sshd -T` says passwords are off but the server still accepts them | Config changed on disk; the running daemon has not reloaded |
| Password auth still allowed after adding a hardening file | File numbered above `50-cloud-init.conf`. First match wins |
| Key auth silently falls back to password | Wrong permissions on `~/.ssh`, or a `^M` on the key line |
| `ssh host "sudo ..."` fails | `sudo` refuses a non-TTY. Use `ssh -t` |
| `ssh host "kubectl ..."` cannot read the kubeconfig | `~/.bashrc` returns early for non-interactive shells, so exports never run |
| Cross-node pod traffic vanishes with no error | ufw `DEFAULT_FORWARD_POLICY` still `DROP` |
