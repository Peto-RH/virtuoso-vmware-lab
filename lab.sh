#!/usr/bin/env bash
set -euo pipefail
umask 077

lab_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
container=virtuoso-vmware-lab
image=localhost/virtuoso-vmware-lab:govmomi-0.52.0

init() {
    command -v openssl >/dev/null
    mkdir -p "$lab_dir/tls" "$lab_dir/auth"
    chmod 700 "$lab_dir/tls" "$lab_dir/auth"
    if [[ ! -f "$lab_dir/auth/password" ]]; then
        printf '%s' 'lab-only-password' > "$lab_dir/auth/password"
    fi
    chmod 600 "$lab_dir/auth/password"

    if [[ ! -f "$lab_dir/tls/server.crt" ]]; then
        openssl req -x509 -newkey rsa:2048 -noenc -days 365 \
            -keyout "$lab_dir/tls/ca.key" -out "$lab_dir/tls/ca.crt" \
            -subj '/CN=Local VMware lab CA' \
            -addext 'basicConstraints=critical,CA:TRUE' \
            -addext 'keyUsage=critical,keyCertSign,cRLSign'
        openssl req -new -newkey rsa:2048 -noenc \
            -keyout "$lab_dir/tls/server.key" -out "$lab_dir/tls/server.csr" \
            -subj '/CN=localhost'
        cat > "$lab_dir/tls/server.ext" <<'EOF'
subjectAltName=DNS:localhost,IP:127.0.0.1
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
EOF
        openssl x509 -req -days 365 -in "$lab_dir/tls/server.csr" \
            -CA "$lab_dir/tls/ca.crt" -CAkey "$lab_dir/tls/ca.key" -CAcreateserial \
            -out "$lab_dir/tls/server.crt" -extfile "$lab_dir/tls/server.ext"
    fi
}

govc() {
    podman exec \
        --env GOVC_URL=https://127.0.0.1:8989/sdk \
        --env GOVC_USERNAME=reporter \
        --env GOVC_PASSWORD=/auth/password \
        --env GOVC_TLS_CA_CERTS=/tls/ca.crt \
        --env GOVC_INSECURE=false \
        --env GOVC_PERSIST_SESSION=false \
        "$container" /usr/local/bin/govc "$@"
}

wait_ready() {
    for ((attempt=0; attempt<90; attempt++)); do
        if curl --silent --fail --connect-timeout 1 --max-time 2 \
            --noproxy '*' --cacert "$lab_dir/tls/ca.crt" \
            https://127.0.0.1:8989/ready >/dev/null; then
            printf 'Ready: https://127.0.0.1:8989/sdk\n'
            return
        fi
        if [[ "$(podman inspect --format '{{.State.Running}}' "$container" 2>/dev/null || true)" != true ]]; then
            podman logs "$container" >&2 || true
            printf 'Container is not running. Use ./lab.sh down before starting again.\n' >&2
            return 1
        fi
        sleep 1
    done
    podman logs "$container"
    printf 'Simulator did not become ready within 90 attempts.\n' >&2
    return 1
}

case "${1:-help}" in
    init)
        init
        ;;
    build)
        podman build --tag "$image" --file "$lab_dir/Containerfile" "$lab_dir"
        ;;
    up)
        command -v curl >/dev/null
        init
        if podman container exists "$container"; then
            printf 'Existing lab container; keeping current inventory.\n'
            wait_ready
            exit
        fi
        if ! podman image exists "$image"; then
            "$lab_dir/lab.sh" build
        fi
        podman run --detach --name "$container" \
            --userns=keep-id --user "$(id -u):$(id -g)" \
            --tmpfs /tmp:rw,mode=1777 \
            --publish 127.0.0.1:8989:8989 \
            --volume "$lab_dir/tls:/tls:ro,Z" \
            --volume "$lab_dir/auth:/auth:ro,Z" \
            "$image" --counts "${VM_COUNTS:-0,1,2,3,4,5}"
        wait_ready
        ;;
    down)
        if podman container exists "$container"; then
            podman stop --time 10 "$container"
            if podman container exists "$container"; then
                podman rm "$container"
            fi
        fi
        ;;
    logs)
        podman logs "$container"
        ;;
    govc)
        shift
        govc "$@"
        ;;
    help|--help|-h)
        cat <<'EOF'
./lab.sh up                     Build if needed, create server TLS/login, start lab
./lab.sh govc find / -type h     Inspect simulated ESXi hosts
./lab.sh govc find / -type m     Inspect simulated VMs
./lab.sh logs                   Show simulator startup log
./lab.sh down                   Stop/remove container; inventory is discarded
./lab.sh build                  Rebuild image after editing Go source
./lab.sh init                   Generate missing server TLS and login password

VM_COUNTS=1,2,3,4,5,6 ./lab.sh up   Custom counts (stop existing lab first)
See README.md for connection details and inventory controls.
EOF
        ;;
    *)
        printf 'Unknown command: %s; use ./lab.sh help\n' "$1" >&2
        exit 2
        ;;
esac
