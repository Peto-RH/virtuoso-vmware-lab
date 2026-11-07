package main

import (
	"context"
	"crypto/tls"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/vmware/govmomi/find"
	"github.com/vmware/govmomi/object"
	"github.com/vmware/govmomi/session"
	"github.com/vmware/govmomi/simulator"
	"github.com/vmware/govmomi/vim25"
	"github.com/vmware/govmomi/vim25/soap"
	"github.com/vmware/govmomi/vim25/types"
)

func main() {
	if err := run(); err != nil {
		log.Print(err)
		os.Exit(1)
	}
}

func run() error {
	listen := flag.String("listen", "0.0.0.0:8989", "HTTPS listen address")
	certPath := flag.String("cert", "/tls/server.crt", "server certificate")
	keyPath := flag.String("key", "/tls/server.key", "server private key")
	caPath := flag.String("ca", "/tls/ca.crt", "CA for bootstrap client")
	passwordPath := flag.String("password-file", "/auth/password", "server login password file")
	countsArg := flag.String("counts", "0,1,2,3,4,5", "VM counts for DC0 H0..H2, then DC1 H0..H2")
	flag.Parse()
	counts, err := parseCounts(*countsArg)
	if err != nil {
		return err
	}
	passwordBytes, err := os.ReadFile(*passwordPath)
	if err != nil {
		return fmt.Errorf("read lab password: %w", err)
	}
	password, hadCRLF := strings.CutSuffix(string(passwordBytes), "\r\n")
	if !hadCRLF {
		password = strings.TrimSuffix(password, "\n")
	}
	if password == "" {
		return fmt.Errorf("lab password must not be empty")
	}
	cert, err := tls.LoadX509KeyPair(*certPath, *keyPath)
	if err != nil {
		return fmt.Errorf("load server TLS certificate: %w", err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	model := simulator.VPX()
	model.Datacenter, model.Host, model.Cluster, model.Machine = 2, 3, 0, 0
	if err := model.Create(); err != nil {
		return fmt.Errorf("create inventory: %w", err)
	}
	defer model.Remove()

	// Give each host distinct DNS settings as well as an inventory name.
	hosts := model.Map().All("HostSystem")
	sort.Slice(hosts, func(i, j int) bool {
		return hosts[i].(*simulator.HostSystem).Name < hosts[j].(*simulator.HostSystem).Name
	})
	for i, entity := range hosts {
		host := entity.(*simulator.HostSystem)
		host.Config.Network.DnsConfig = &types.HostDnsConfig{
			HostName:   fmt.Sprintf("dc%d-esxi%d", i/3+1, i%3+1),
			DomainName: "lab.test",
		}
		host.Hardware.SystemInfo.Uuid = fmt.Sprintf("10000000-0000-4000-8000-%012d", i+1)
		host.Summary.Hardware.Uuid = host.Hardware.SystemInfo.Uuid
	}
	model.Service.TLS = &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{cert}}
	model.Service.Listen = &url.URL{Host: *listen, User: url.UserPassword("reporter", password)}
	var ready atomic.Bool
	model.Service.HandleFunc("/ready", func(w http.ResponseWriter, _ *http.Request) {
		if !ready.Load() {
			http.Error(w, "initializing inventory", http.StatusServiceUnavailable)
			return
		}
		fmt.Fprintln(w, "ready")
	})
	server := model.Service.NewServer()
	defer server.Close()

	bootstrapCtx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	endpoint := *server.URL
	_, port, err := net.SplitHostPort(endpoint.Host)
	if err != nil {
		return err
	}
	endpoint.Host = net.JoinHostPort("127.0.0.1", port)
	endpoint.User = nil
	transport := soap.NewClient(&endpoint, false)
	defer transport.CloseIdleConnections()
	if err := transport.SetRootCAs(*caPath); err != nil {
		return err
	}
	client, err := vim25.NewClient(bootstrapCtx, transport)
	if err != nil {
		return fmt.Errorf("connect bootstrap client: %w", err)
	}
	sessions := session.NewManager(client)
	if err := sessions.Login(bootstrapCtx, url.UserPassword("reporter", password)); err != nil {
		return fmt.Errorf("bootstrap login failed")
	}
	if err := populate(bootstrapCtx, client, counts); err != nil {
		return fmt.Errorf("populate inventory: %w", err)
	}
	if err := sessions.Logout(bootstrapCtx); err != nil {
		return fmt.Errorf("bootstrap logout failed")
	}
	ready.Store(true)
	log.Printf("ready: 2 datacenters, 6 ESXi hosts, VM counts %v; inventory is in memory", counts)
	<-ctx.Done()
	return nil
}

func parseCounts(value string) ([]int, error) {
	parts := strings.Split(value, ",")
	if len(parts) != 6 {
		return nil, fmt.Errorf("counts must contain six comma-separated nonnegative integers")
	}
	counts := make([]int, 6)
	for i, part := range parts {
		n, err := strconv.Atoi(strings.TrimSpace(part))
		if err != nil || n < 0 {
			return nil, fmt.Errorf("invalid VM count at position %d", i+1)
		}
		counts[i] = n
	}
	return counts, nil
}

func populate(ctx context.Context, client *vim25.Client, counts []int) error {
	finder := find.NewFinder(client, false)
	for dcIndex := 0; dcIndex < 2; dcIndex++ {
		dc, err := finder.Datacenter(ctx, fmt.Sprintf("/DC%d", dcIndex))
		if err != nil {
			return err
		}
		finder.SetDatacenter(dc)
		folders, err := dc.Folders(ctx)
		if err != nil {
			return err
		}
		for hostIndex := 0; hostIndex < 3; hostIndex++ {
			name := fmt.Sprintf("DC%d_H%d", dcIndex, hostIndex)
			host, err := finder.HostSystem(ctx, name)
			if err != nil {
				return err
			}
			pool, err := host.ResourcePool(ctx)
			if err != nil {
				return err
			}
			index := dcIndex*3 + hostIndex
			for vmIndex := 0; vmIndex < counts[index]; vmIndex++ {
				spec := types.VirtualMachineConfigSpec{
					Name:    fmt.Sprintf("%s_VM%d", name, vmIndex),
					Uuid:    fmt.Sprintf("20000000-0000-4000-8000-%012d", index*1000+vmIndex+1),
					GuestId: "otherLinux64Guest", NumCPUs: 2, MemoryMB: 2048,
					Files: &types.VirtualMachineFileInfo{VmPathName: "[LocalDS_0]"},
				}
				task, err := folders.VmFolder.CreateVM(ctx, spec, pool, host)
				if err != nil {
					return err
				}
				result, err := task.WaitForResult(ctx, nil)
				if err != nil {
					return err
				}
				vm := object.NewVirtualMachine(client, result.Result.(types.ManagedObjectReference))
				// Repeat on, off, suspended on each host.
				if vmIndex%3 != 1 {
					task, err = vm.PowerOn(ctx)
					if err != nil {
						return err
					}
					if err := task.Wait(ctx); err != nil {
						return err
					}
				}
				if vmIndex%3 == 2 {
					task, err = vm.Suspend(ctx)
					if err != nil {
						return err
					}
					if err := task.Wait(ctx); err != nil {
						return err
					}
				}
			}
		}
	}
	return nil
}
