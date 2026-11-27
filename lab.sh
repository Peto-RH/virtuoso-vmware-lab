#!/usr/bin/env bash
set -euo pipefail
umask 077

lab_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
container=virtuoso-vmware-lab
image=localhost/virtuoso-vmware-lab:govmomi-0.52.0-v2
tls_dir="$lab_dir/tls"
auth_dir="$lab_dir/auth"

require_command() {
    if ! command -v "$1" >/dev/null; then
        printf '%s is required. See README.md for setup.\n' "$1" >&2
        return 1
    fi
}

generate_tls() (
    local ca serial
    local temp="$tls_dir/.initializing"
    # Serialize publication of the CA and server key pairs.
    if ! mkdir "$temp"; then
        printf 'Could not create tls/.initializing. If another init is running, retry when it finishes.\n' >&2
        return 1
    fi
    trap 'rm -f "$temp"/*; rmdir "$temp"' EXIT
    if [[ -s "$tls_dir/server.crt" && -s "$tls_dir/server.key" ]]; then
        return
    fi

    cat > "$temp/req.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ca_ext
[dn]
[ca_ext]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
EOF
    ca="$tls_dir"
    if [[ ! -e "$tls_dir/ca.crt" && ! -e "$tls_dir/ca.key" ]]; then
        ca="$temp"
        openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
            -config "$temp/req.cnf" -subj '/CN=Local VMware lab CA' \
            -keyout "$ca/ca.key" -out "$ca/ca.crt"
    elif [[ ! -s "$tls_dir/ca.crt" || ! -s "$tls_dir/ca.key" ]]; then
        printf 'Both tls/ca.crt and tls/ca.key are needed to issue a server certificate.\n' >&2
        return 1
    fi

    openssl req -new -newkey rsa:2048 -nodes \
        -config "$temp/req.cnf" -subj '/CN=localhost' \
        -keyout "$temp/server.key" -out "$temp/server.csr"
    cat > "$temp/server.ext" <<'EOF'
subjectAltName=DNS:localhost,IP:127.0.0.1
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
EOF
    serial=$(openssl rand -hex 16)
    openssl x509 -req -days 365 -in "$temp/server.csr" \
        -CA "$ca/ca.crt" -CAkey "$ca/ca.key" -set_serial "0x$serial" \
        -out "$temp/server.crt" -extfile "$temp/server.ext"

    if [[ "$ca" == "$temp" ]]; then
        mv "$ca/ca.key" "$ca/ca.crt" "$tls_dir/"
    fi
    if [[ -e "$tls_dir/server.crt" ]]; then
        mv "$tls_dir/server.crt" "$temp/previous.crt"
    fi
    mv "$temp/server.key" "$tls_dir/server.key"
    mv "$temp/server.crt" "$tls_dir/server.crt"
)

init() {
    require_command openssl
    mkdir -p "$tls_dir" "$auth_dir"
    chmod 700 "$tls_dir" "$auth_dir"
    if [[ ! -f "$auth_dir/password" ]]; then
        printf '%s' 'lab-only-password' > "$auth_dir/password"
    fi
    chmod 600 "$auth_dir/password"

    if [[ ! -s "$tls_dir/server.crt" || ! -s "$tls_dir/server.key" ]]; then
        generate_tls
    fi
    if [[ ! -s "$tls_dir/ca.crt" ]]; then
        printf 'Missing tls/ca.crt. Restore the CA certificate before starting the lab.\n' >&2
        return 1
    fi
}

build() {
    podman build --tag "$image" --file "$lab_dir/Containerfile" "$lab_dir"
}

start_lab() (
    local file prefix name id
    local -a secrets=() mounts=()

    if ! podman image exists "$image"; then
        build
    fi

    # Stdin transfers the files from this checkout even with a remote Podman engine.
    prefix="$container-$(openssl rand -hex 8)"
    trap 'if [[ -n "${secrets[*]:-}" ]]; then podman secret rm --ignore "${secrets[@]}" >/dev/null; fi' EXIT
    for file in tls/ca.crt tls/server.crt tls/server.key auth/password; do
        name="$prefix-${file##*/}"
        id=$(podman secret create "$name" - < "$lab_dir/$file")
        secrets+=("$id")
        mounts+=(--secret "$id,target=/$file,uid=10001,gid=10001,mode=0400")
    done

    podman run --detach --name "$container" \
        --user 10001:10001 \
        --tmpfs /tmp:rw,mode=1777 \
        --publish 127.0.0.1:8989:8989 \
        "${mounts[@]}" \
        "$image" --counts "${VM_COUNTS:-0,1,2,3,4,5}"
)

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
            --noproxy '*' --cacert "$tls_dir/ca.crt" \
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
    build|up|down|logs|govc)
        require_command podman
        if ! podman info >/dev/null; then
            if [[ "$(uname -s)" == Darwin ]]; then
                printf 'Start your Podman machine and check that podman info works.\n' >&2
            fi
            exit 1
        fi
        ;;
esac

case "${1:-help}" in
    init)
        init
        ;;
    build)
        build
        ;;
    up)
        require_command curl
        init
        if podman container exists "$container"; then
            if [[ "$(podman inspect --format '{{.State.Running}}' "$container")" == true ]]; then
                printf 'Existing lab container. Keeping current inventory.\n'
            else
                podman start "$container"
            fi
        else
            start_lab
        fi
        wait_ready
        ;;
    down)
        podman stop --ignore --time 10 "$container"
        podman rm --ignore "$container"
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

VM_COUNTS=1,2,3,4,5,6 ./lab.sh up   Custom counts (run ./lab.sh down first)
See README.md for connection details and inventory controls.
EOF
        ;;
    *)
        printf 'Unknown command: %s; use ./lab.sh help\n' "$1" >&2
        exit 2
        ;;
esac
