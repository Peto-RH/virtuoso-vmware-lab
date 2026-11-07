# Local VMware lab

A standalone vCenter API simulator in one rootless Podman container:
**2 datacenters, 3 ESXi hosts each**, with **0, 1, 2, 3, 4, and 5 VMs**.
VMs have mixed power states. This simulates VMware APIs; it does not boot ESXi
or guest operating systems or provide a vCenter web UI.

Requires Podman, Bash, OpenSSL 3, and curl. The first build needs internet access.

```bash
cd ~/src/virtuoso-vmware-lab
./lab.sh up
```

The lab creates its own server certificates and login password. It runs
independently of any client application.

| Connection setting | Value |
| --- | --- |
| HTTPS SOAP endpoint | `https://127.0.0.1:8989/sdk` |
| Published port | TCP 8989, loopback only |
| Username | `reporter` |
| Default password | `lab-only-password` (stored in `auth/password`) |
| Public CA certificate | `tls/ca.crt` |

Configure your client separately to trust the lab CA. Copy **only `tls/ca.crt`**
to a location readable by that client or its service account. Localhost and
running as root do not bypass certificate verification. The certificate covers
`localhost` and `127.0.0.1`.

Inspect inventory or change VM power using the bundled govc client:

```bash
./lab.sh govc about
./lab.sh govc find / -type h
./lab.sh govc find / -type m
./lab.sh govc vm.power -dc DC1 -off DC1_H2_VM0
./lab.sh govc vm.power -dc DC1 -on DC1_H2_VM0
./lab.sh logs
./lab.sh down
```

Choose six VM counts when starting a new container (DC0's three hosts, then DC1's):

```bash
./lab.sh down
VM_COUNTS=1,2,3,4,5,6 ./lab.sh up
```

Stopping the server discards inventory changes. Server TLS files and login
password persist. After editing the launcher, use `down`, `build`, then `up`.
