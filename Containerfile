FROM docker.io/library/golang:1.25 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
RUN set -eu; \
    case "$(go env GOARCH)" in \
        amd64) asset=govc_Linux_x86_64.tar.gz; digest=cd18ceff7418189ddf96851c410713cfc38f5b79560fdea831f1bfcc74d09c3f ;; \
        arm64) asset=govc_Linux_arm64.tar.gz; digest=a866bc01f4cb52bfc6326041e757db8af6995740a479dee0ccc47df2462926b8 ;; \
        *) printf 'Unsupported architecture: %s\n' "$(go env GOARCH)" >&2; exit 1 ;; \
    esac; \
    curl --fail --silent --show-error --location --retry 3 \
        "https://github.com/vmware/govmomi/releases/download/v0.52.0/$asset" -o "$asset"; \
    printf '%s  %s\n' "$digest" "$asset" | sha256sum --check; \
    mkdir -p /out; \
    tar -xzf "$asset" -C /out govc; \
    rm "$asset"
COPY cmd ./cmd
RUN CGO_ENABLED=0 go build -buildvcs=false -trimpath -o /out/vmware-lab ./cmd/lab

FROM scratch
COPY --from=build /out/vmware-lab /usr/local/bin/vmware-lab
COPY --from=build /out/govc /usr/local/bin/govc
EXPOSE 8989
ENTRYPOINT ["/usr/local/bin/vmware-lab"]
