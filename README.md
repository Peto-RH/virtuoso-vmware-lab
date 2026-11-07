# Local VMware lab

A vCenter API simulator for testing VMware clients. Runs in one rootless Podman
container with **2 datacenters, 3 hosts each**, and **0, 1, 2, 3, 4, and 5 VMs**
across those hosts. VMs have mixed power states. It simulates APIs without
running guest operating systems or providing a vCenter web UI.

Use a Linux environment with [Podman](https://podman.io/docs/installation),
Bash, OpenSSL 3, and curl installed. Podman should work as your normal user
(`podman info`). On Windows, run these steps inside a WSL2 Linux distribution;
on macOS, use a Linux VM. Install the tools and keep the checkout inside that
Linux environment.

The first build needs internet access. Go, govc, and a VMware installation are
not required on the host. Local TCP port 8989 must be available.

Clone or download this repository into any writable directory, open a Bash
terminal in the repository root, and run:

```bash
./lab.sh up
```

This generates missing certificates and credentials, builds the image if needed,
and starts the server in the background. Wait for
`Ready: https://127.0.0.1:8989/sdk`.

The local CA, server certificate, and private keys are created in `tls/`; the
login password is stored in `auth/password`. No manual certificate setup is
needed. These files are ignored by Git and reused on later starts. Run
`./lab.sh init` to generate them without starting the server.

| Connection setting | Value |
| --- | --- |
| HTTPS SOAP endpoint | `https://127.0.0.1:8989/sdk` |
| Published port | TCP 8989, loopback only |
| Username | `reporter` |
| Default password | `lab-only-password` (stored in `auth/password`) |
| Public CA certificate | `tls/ca.crt` |

Configure your client's CA trust using `tls/ca.crt`, copying it to a readable
location if needed. The endpoint is local to the machine running Podman, and
the certificate covers `localhost` and `127.0.0.1`.

Check the connection, inspect inventory, or stop the server:

```bash
./lab.sh govc about
./lab.sh govc find / -type h
./lab.sh govc find / -type m
./lab.sh logs
./lab.sh down
```

Choose six VM counts when starting a new container (DC0's three hosts, then DC1's):

```bash
./lab.sh down
VM_COUNTS=1,2,3,4,5,6 ./lab.sh up
```

Stopping the server discards inventory changes. Server TLS files and login
password persist. After changing Go source, use `./lab.sh down`,
`./lab.sh build`, then `./lab.sh up`.
