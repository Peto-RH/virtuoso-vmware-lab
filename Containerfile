FROM docker.io/vmware/govc:v0.52.0 AS govc

FROM docker.io/library/golang:1.25 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd ./cmd
RUN CGO_ENABLED=0 go build -buildvcs=false -trimpath -o /out/vmware-lab ./cmd/lab

FROM scratch
COPY --from=build /out/vmware-lab /usr/local/bin/vmware-lab
COPY --from=govc /govc /usr/local/bin/govc
EXPOSE 8989
ENTRYPOINT ["/usr/local/bin/vmware-lab"]
