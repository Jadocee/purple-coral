# 7. Known gaps

The gaps still open on this VM. Each keeps its number, so a reference such
as "section 7, item 2" reads here. A gap that closes is removed, and its
fix is described where it now lives. A new gap takes the next number.

### 1. No run against GitHub has been made

Renovate has not opened a pull request from this VM. Its install ran in
Debian 13 under systemd against a stand-in for GitHub, and its container
has looked up the whole repository with no token (docs/records.md). The
token is the operator's to make. The first run with it is worth reading
whole: `make run`, then `make logs`. Its first move of a stack's pin is
also the first run of the tasks after a move, which install Python in the
container before `tools/estate.py` runs (docs/records.md).

### 2. Its memory is reckoned, not measured on a run that pushes

1.5 GiB comes from lookups that peaked at up to 732 MiB in the container.
A run that clones, branches and runs `tools/estate.py` after each move may
need more. With this VM, the guests' maxima pass the host's 16 GB, and
their disks the thin pool, which ballooning, KSM and thin provisioning
carry until one is used in full (the gateway's docs/08-proxmox.md, section
10). Read the first real run's peak on the VM's memory graph in Proxmox
(docs/01-proxmox.md, section 2) and set the VM's memory from it.

### 3. No scan has run on this VM

`scan.sh` has run against stand-ins, and its units in a Debian 13 box
under systemd, where no registry could be reached (docs/records.md). Trivy
has not read an image here, as the account `renovate`, through this VM's
firewall, with its databases on this disk. The first `make scan` after an
install is worth reading whole: its time, its disk's peak and the memory
graph in Proxmox (docs/01-proxmox.md, section 2).

### 4. `smoke.sh`'s IPv6 check has not run on a host with IPv6

The test kernels had no IPv6, so its ping of `ff02::1` ran against
stand-ins for `ip` and `ping`. `validate.sh` walks the lines of table inet
renovate that let an answer through, which are the apps VM's (the estate's
docs/decisions.md, A VM's own firewall lets its IPv6 check fail). No kernel
has yet passed an answer through this table. `sudo make smoke` on the VM
with its firewall off in Proxmox settles it: the check must name each LAN
host that answers.
