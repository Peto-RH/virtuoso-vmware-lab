# Local VMware lab

A vCenter API simulator for testing VMware clients. Runs in one rootless Podman
container with **2 datacenters, 3 hosts each**, and **0, 1, 2, 3, 4, and 5 VMs**
across those hosts. VMs have mixed power states. It simulates APIs without
running guest operating systems or providing a vCenter web UI.

## Setup on Fedora and macOS

Install Podman for your platform. The lab also uses Bash, `openssl`, and curl.
The system versions of these three tools can be used on macOS (Intel and Apple
Silicon). [Podman installation instructions](https://podman.io/docs/installation)

On Fedora, run Podman as your normal user. On macOS, run the lab from Terminal
with the repository checked out on your Mac. If you need a Podman machine, run
`podman machine init` once. Start the machine with `podman machine start` when
needed. If you already have a running machine, use its rootless connection.
On Windows, run the lab from a WSL2 Linux distribution with rootless Podman.

On either platform, check that Podman is available and that the selected
connection is rootless. This command should print `true`.

```bash
podman info --format '{{.Host.Security.Rootless}}'
```

If the macOS machine has multiple connections, run `podman system connection list`
and set `CONTAINER_CONNECTION` to its rootless connection in your terminal.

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

When creating a container, the script passes the server certificate, server
key, public CA certificate, and login password as Podman secrets. To change
the password, put the new value on one line in `auth/password` without
surrounding whitespace, then run `./lab.sh down` and `./lab.sh up`.

| Connection setting | Value |
| --- | --- |
| HTTPS SOAP endpoint | `https://127.0.0.1:8989/sdk` |
| Published port | TCP 8989, loopback only |
| Username | `reporter` |
| Default password | `lab-only-password` (stored in `auth/password`) |
| Public CA certificate | `tls/ca.crt` |

Configure your client's CA trust using `tls/ca.crt`, copying it to a readable
location if needed. The certificate covers `localhost` and `127.0.0.1`. On
macOS, Podman forwards the loopback port from its machine so clients on your
Mac can connect to `https://127.0.0.1:8989/sdk`.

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

Stopping the server discards inventory changes. If the container is still
present, `./lab.sh up` restarts it with the VM counts it was created with.
`./lab.sh down` removes the container. Server TLS files and the login password
persist on the host.

To move a lab created by an earlier version to the updated image, run
`./lab.sh down` and `./lab.sh up`. The first start builds the
`govmomi-0.52.0-v2` image if needed. After changing Go source, use
`./lab.sh down`, `./lab.sh build`, then `./lab.sh up`.
